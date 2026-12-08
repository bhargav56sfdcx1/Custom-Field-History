/**
 * Admin API for the Big Object archive tab.
 *
 * Object eligibility and the job on/off switch both live on Field_History_Config__mdt.
 * Object sentinel rows carry Archive_Enabled__c. One reserved record,
 * Object_API_Name__c = Archive_Job and Field_API_Name__c = *, carries
 * Object_Enabled__c (the job switch) and Retention_Days__c.
 *
 * The next run is read from CronTrigger. Past runs are read from AsyncApexJob.
 */
public with sharing class FieldHistoryArchiveController {

    public static final String SCHEDULE_NAME = FieldHistoryArchiveBatch.SCHEDULE_NAME;
    public static final String NIGHTLY_CRON = '0 0 2 * * ?';
    private static final Integer MIN_RETENTION_DAYS = 1;
    private static final Integer MAX_RETENTION_DAYS = 3650;
    private static final Integer HISTORY_LIMIT = 25;

    /** Injected configuration for tests. Null reads Field_History_Config__mdt. */
    @TestVisible
    private static List<Field_History_Config__mdt> configOverride;

    @AuraEnabled
    public static ArchiveSetup getSetup() {
        try {
            return buildSetup(loadConfigs());
        } catch (Exception e) {
            throw auraException(e);
        }
    }

    /**
     * Saves the job switch, retention, and which objects the batch may archive.
     * Turning the job off also stops the schedule and any running batch.
     */
    @AuraEnabled
    public static Id saveSetup(Boolean jobEnabled, Integer retentionDays, List<String> archiveObjectNames) {
        try {
            List<Field_History_Config__mdt> configs = loadConfigs();
            Set<String> selected = normalizeSelection(archiveObjectNames);
            Integer days = retentionDays == null
                ? FieldHistoryArchiveBatch.DEFAULT_RETENTION_DAYS
                : retentionDays;
            validateRetention(days);
            validateSelection(selected, configuredObjects(configs));
            if (jobEnabled != true) {
                stopSchedule();
            }
            return deploy(configs, jobEnabled == true, days, selected);
        } catch (Exception e) {
            throw auraException(e);
        }
    }

    /** Schedules the nightly archive. The job record must already be turned on. */
    @AuraEnabled
    public static void startSchedule() {
        try {
            ArchiveSetup setup = buildSetup(loadConfigs());
            if (setup.jobEnabled != true) {
                throw new FieldHistoryException(
                    'Turn the archive job on and save it before starting the schedule.'
                );
            }
            if (!hasSelectedObject(setup.objects)) {
                throw new FieldHistoryException(
                    'Choose at least one object for the archive batch before starting the schedule.'
                );
            }
            if (setup.schedule != null) {
                throw new FieldHistoryException(
                    'The archive job is already scheduled. Stop it before starting it again.'
                );
            }
            System.schedule(
                SCHEDULE_NAME,
                NIGHTLY_CRON,
                new FieldHistoryArchiveBatch(setup.retentionDays)
            );
        } catch (Exception e) {
            throw auraException(e);
        }
    }

    /** Stops the schedule and any archive batch that is still queued or running. */
    @AuraEnabled
    public static void stopSchedule() {
        try {
            for (CronTrigger job : [
                SELECT Id
                FROM CronTrigger
                WHERE CronJobDetail.Name = :SCHEDULE_NAME
            ]) {
                System.abortJob(job.Id);
            }
            for (AsyncApexJob job : [
                SELECT Id
                FROM AsyncApexJob
                WHERE ApexClass.Name = 'FieldHistoryArchiveBatch'
                AND JobType = 'BatchApex'
                AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')
            ]) {
                System.abortJob(job.Id);
            }
        } catch (Exception e) {
            throw auraException(e);
        }
    }

    private static ArchiveSetup buildSetup(List<Field_History_Config__mdt> configs) {
        Map<String, ObjectRow> objects = new Map<String, ObjectRow>();
        Field_History_Config__mdt job;
        for (Field_History_Config__mdt cfg : configs) {
            if (cfg == null || String.isBlank(cfg.Object_API_Name__c)) {
                continue;
            }
            if (isJob(cfg)) {
                job = cfg;
                continue;
            }
            String key = cfg.Object_API_Name__c;
            ObjectRow row = objects.get(key);
            if (row == null) {
                row = new ObjectRow();
                row.objectApiName = key;
                objects.put(key, row);
            }
            if (FieldHistoryConfigProvider.isSentinel(cfg)) {
                row.archiveEnabled = cfg.Archive_Enabled__c == true;
                row.developerName = cfg.DeveloperName;
                row.objectEnabled = cfg.Object_Enabled__c != false;
                row.hasSentinel = true;
            } else if (cfg.Active__c == true) {
                row.hasFields = true;
            }
        }

        ArchiveSetup setup = new ArchiveSetup();
        setup.jobEnabled = job != null && job.Object_Enabled__c != false;
        setup.jobRecordExists = job != null;
        setup.retentionDays = job == null || job.Retention_Days__c == null || job.Retention_Days__c <= 0
            ? FieldHistoryArchiveBatch.DEFAULT_RETENTION_DAYS
            : Integer.valueOf(job.Retention_Days__c);
        setup.objects = new List<ObjectRow>();
        for (ObjectRow row : objects.values()) {
            if (row.hasFields == true || row.hasSentinel == true) {
                setup.objects.add(row);
            }
        }
        setup.objects.sort();
        setup.schedule = loadSchedule();
        setup.runs = loadRuns();
        return setup;
    }

    private static ScheduleInfo loadSchedule() {
        List<CronTrigger> jobs = [
            SELECT Id, State, NextFireTime, PreviousFireTime, TimesTriggered, CronExpression
            FROM CronTrigger
            WHERE CronJobDetail.Name = :SCHEDULE_NAME
            LIMIT 1
        ];
        if (jobs.isEmpty()) {
            return null;
        }
        CronTrigger job = jobs[0];
        ScheduleInfo info = new ScheduleInfo();
        info.cronTriggerId = job.Id;
        info.state = job.State;
        info.nextFireTime = job.NextFireTime;
        info.previousFireTime = job.PreviousFireTime;
        info.timesTriggered = job.TimesTriggered;
        info.cronExpression = job.CronExpression;
        return info;
    }

    private static List<JobRun> loadRuns() {
        List<JobRun> runs = new List<JobRun>();
        for (AsyncApexJob job : [
            SELECT Status, JobItemsProcessed, TotalJobItems, NumberOfErrors,
                   CreatedDate, CompletedDate, ExtendedStatus
            FROM AsyncApexJob
            WHERE ApexClass.Name = 'FieldHistoryArchiveBatch'
            AND JobType = 'BatchApex'
            ORDER BY CreatedDate DESC
            LIMIT :HISTORY_LIMIT
        ]) {
            JobRun run = new JobRun();
            run.jobId = job.Id;
            run.status = job.Status;
            run.batchesProcessed = job.JobItemsProcessed;
            run.totalBatches = job.TotalJobItems;
            run.errors = job.NumberOfErrors;
            run.createdDate = job.CreatedDate;
            run.completedDate = job.CompletedDate;
            run.message = job.ExtendedStatus;
            runs.add(run);
        }
        return runs;
    }

    private static Id deploy(
        List<Field_History_Config__mdt> configs,
        Boolean jobEnabled,
        Integer retentionDays,
        Set<String> selected
    ) {
        Metadata.DeployContainer container = new Metadata.DeployContainer();
        Set<String> written = new Set<String>();
        for (Field_History_Config__mdt cfg : configs) {
            if (cfg == null || String.isBlank(cfg.Object_API_Name__c) || isJob(cfg)) {
                continue;
            }
            if (!FieldHistoryConfigProvider.isSentinel(cfg)) {
                continue;
            }
            written.add(cfg.Object_API_Name__c.toLowerCase());
            container.addMetadata(objectRecord(
                cfg.DeveloperName,
                cfg.Object_API_Name__c,
                cfg.Object_Enabled__c != false,
                containsIgnoreCase(selected, cfg.Object_API_Name__c)
            ));
        }
        for (String objectApiName : configuredObjects(configs)) {
            if (written.contains(objectApiName.toLowerCase())) {
                continue;
            }
            container.addMetadata(objectRecord(
                null,
                objectApiName,
                true,
                containsIgnoreCase(selected, objectApiName)
            ));
        }
        container.addMetadata(jobRecord(jobEnabled, retentionDays));

        if (Test.isRunningTest()) {
            return null;
        }
        return Metadata.Operations.enqueueDeployment(container, new FieldHistoryMetadataDeployCallback());
    }

    private static Metadata.CustomMetadata objectRecord(
        String developerName,
        String objectApiName,
        Boolean objectEnabled,
        Boolean archiveEnabled
    ) {
        String devName = String.isNotBlank(developerName)
            ? developerName
            : developerName(objectApiName, 'OBJECT');
        Metadata.CustomMetadata cm = new Metadata.CustomMetadata();
        cm.fullName = 'Field_History_Config.' + devName;
        cm.label = fit(objectApiName + ' Object');
        cm.values = new List<Metadata.CustomMetadataValue>();
        cm.values.add(value('Object_API_Name__c', objectApiName));
        cm.values.add(value('Field_API_Name__c', FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD));
        cm.values.add(value('Object_Enabled__c', objectEnabled));
        cm.values.add(value('Archive_Enabled__c', archiveEnabled));
        cm.values.add(value('Active__c', true));
        cm.values.add(value('Track_On_Create__c', false));
        cm.values.add(value('Track_On_Update__c', false));
        cm.values.add(value('Track_On_Delete__c', false));
        cm.values.add(value('Track_On_Undelete__c', false));
        return cm;
    }

    private static Metadata.CustomMetadata jobRecord(Boolean jobEnabled, Integer retentionDays) {
        Metadata.CustomMetadata cm = new Metadata.CustomMetadata();
        cm.fullName = 'Field_History_Config.' + developerName(
            FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT,
            'OBJECT'
        );
        cm.label = 'Archive Job';
        cm.values = new List<Metadata.CustomMetadataValue>();
        cm.values.add(value('Object_API_Name__c', FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT));
        cm.values.add(value('Field_API_Name__c', FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD));
        cm.values.add(value('Object_Enabled__c', jobEnabled));
        cm.values.add(value('Archive_Enabled__c', false));
        cm.values.add(value('Retention_Days__c', retentionDays));
        cm.values.add(value('Active__c', true));
        cm.values.add(value('Track_On_Create__c', false));
        cm.values.add(value('Track_On_Update__c', false));
        cm.values.add(value('Track_On_Delete__c', false));
        cm.values.add(value('Track_On_Undelete__c', false));
        return cm;
    }

    private static void validateRetention(Integer retentionDays) {
        if (retentionDays == null
            || retentionDays < MIN_RETENTION_DAYS
            || retentionDays > MAX_RETENTION_DAYS) {
            throw new FieldHistoryException(
                'Retention days must be a whole number from ' + MIN_RETENTION_DAYS +
                ' to ' + MAX_RETENTION_DAYS + '. The batch moves only history older than that many days.'
            );
        }
    }

    private static void validateSelection(Set<String> selected, Set<String> knownObjects) {
        Set<String> known = new Set<String>();
        for (String name : knownObjects) {
            known.add(name.toLowerCase());
        }
        for (String name : selected) {
            if (name.equalsIgnoreCase(FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT)) {
                throw new FieldHistoryException('Archive_Job is the job switch, not an object to archive.');
            }
            if (!known.contains(name.toLowerCase())) {
                throw new FieldHistoryException(
                    name + ' is not a configured history object, so it cannot be archived.'
                );
            }
        }
    }

    private static Set<String> normalizeSelection(List<String> archiveObjectNames) {
        Set<String> selected = new Set<String>();
        if (archiveObjectNames == null) {
            return selected;
        }
        for (String name : archiveObjectNames) {
            if (String.isBlank(name)) {
                throw new FieldHistoryException('Object API name is required.');
            }
            selected.add(name.trim());
        }
        return selected;
    }

    private static Set<String> configuredObjects(List<Field_History_Config__mdt> configs) {
        Set<String> names = new Set<String>();
        for (Field_History_Config__mdt cfg : configs) {
            if (cfg == null || String.isBlank(cfg.Object_API_Name__c) || isJob(cfg)) {
                continue;
            }
            if (FieldHistoryConfigProvider.isSentinel(cfg) || cfg.Active__c == true) {
                names.add(cfg.Object_API_Name__c);
            }
        }
        return names;
    }

    private static Boolean containsIgnoreCase(Set<String> names, String candidate) {
        if (names == null || candidate == null) {
            return false;
        }
        for (String name : names) {
            if (name != null && name.equalsIgnoreCase(candidate)) {
                return true;
            }
        }
        return false;
    }

    private static Boolean hasSelectedObject(List<ObjectRow> objects) {
        if (objects == null) {
            return false;
        }
        for (ObjectRow row : objects) {
            if (row.archiveEnabled == true) {
                return true;
            }
        }
        return false;
    }

    private static Boolean isJob(Field_History_Config__mdt cfg) {
        return cfg.Object_API_Name__c != null
            && cfg.Object_API_Name__c.equalsIgnoreCase(FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT)
            && FieldHistoryConfigProvider.isSentinel(cfg);
    }

    private static List<Field_History_Config__mdt> loadConfigs() {
        if (configOverride != null) {
            return configOverride;
        }
        return [
            SELECT DeveloperName, MasterLabel, Object_API_Name__c, Field_API_Name__c,
                   Object_Enabled__c, Archive_Enabled__c, Retention_Days__c, Active__c
            FROM Field_History_Config__mdt
        ];
    }

    private static String developerName(String objectApiName, String fieldApiName) {
        String raw = (objectApiName + '_' + fieldApiName).replaceAll('[^a-zA-Z0-9]', '_');
        raw = raw.replaceAll('_+', '_');
        if (raw.startsWith('_')) {
            raw = 'X' + raw;
        }
        if (raw.length() > 40) {
            raw = raw.substring(0, 40);
        }
        if (raw.endsWith('_')) {
            raw = raw.substring(0, raw.length() - 1);
        }
        return raw;
    }

    private static Metadata.CustomMetadataValue value(String fieldName, Object fieldValue) {
        Metadata.CustomMetadataValue entry = new Metadata.CustomMetadataValue();
        entry.field = fieldName;
        entry.value = fieldValue;
        return entry;
    }

    private static String fit(String label) {
        return label != null && label.length() > 40 ? label.substring(0, 40) : label;
    }

    private static AuraHandledException auraException(Exception e) {
        String message = e.getMessage();
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }

    public class ArchiveSetup {
        @AuraEnabled public Boolean jobEnabled;
        @AuraEnabled public Boolean jobRecordExists;
        @AuraEnabled public Integer retentionDays;
        @AuraEnabled public ScheduleInfo schedule;
        @AuraEnabled public List<ObjectRow> objects;
        @AuraEnabled public List<JobRun> runs;
    }

    public class ObjectRow implements Comparable {
        @AuraEnabled public String objectApiName;
        @AuraEnabled public String developerName;
        @AuraEnabled public Boolean archiveEnabled;
        @AuraEnabled public Boolean objectEnabled;
        @AuraEnabled public Boolean hasSentinel;
        @AuraEnabled public Boolean hasFields;

        public Integer compareTo(Object other) {
            ObjectRow that = (ObjectRow) other;
            String left = objectApiName == null ? '' : objectApiName.toLowerCase();
            String right = that.objectApiName == null ? '' : that.objectApiName.toLowerCase();
            return left.compareTo(right);
        }
    }

    public class ScheduleInfo {
        @AuraEnabled public Id cronTriggerId;
        @AuraEnabled public String state;
        @AuraEnabled public Datetime nextFireTime;
        @AuraEnabled public Datetime previousFireTime;
        @AuraEnabled public Integer timesTriggered;
        @AuraEnabled public String cronExpression;
    }

    public class JobRun {
        @AuraEnabled public Id jobId;
        @AuraEnabled public String status;
        @AuraEnabled public Integer batchesProcessed;
        @AuraEnabled public Integer totalBatches;
        @AuraEnabled public Integer errors;
        @AuraEnabled public Datetime createdDate;
        @AuraEnabled public Datetime completedDate;
        @AuraEnabled public String message;
    }
}
