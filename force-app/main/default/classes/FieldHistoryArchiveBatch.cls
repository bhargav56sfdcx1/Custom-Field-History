/**
 * Moves Custom_Field_History__c audit rows into the Custom_Field_History_Archive__b
 * Big Object and then hard-deletes the originals, so audit data no longer consumes
 * standard (billable) data storage while remaining fully retained in the archive.
 *
 * The archive mirrors the Custom Field History structure and adds
 * Original_Created_Date__c to preserve the CreatedDate of each source row.
 *
 * Usage:
 *   // Archive objects whose Field_History_Config__mdt sentinel has Archive_Enabled__c:
 *   Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
 *
 *   // Archive only rows older than 7 days, or pass another number of days.
 *   // Pass 0 to archive every row already saved, including rows created today:
 *   Database.executeBatch(new FieldHistoryArchiveBatch(7), 200);
 *   Database.executeBatch(new FieldHistoryArchiveBatch(0), 200);
 *
 *   // Schedule nightly. The batch uses the saved retention, or 7 days:
 *   System.schedule('Field History Archive',
 *       '0 0 2 * * ?', new FieldHistoryArchiveBatch());
 *
 * Notes:
 *   - Big Object rows are written with Database.insertImmediate. Only source rows
 *     whose archive write succeeds are deleted, so a partial failure never loses data.
 *   - The Big Object index (Object_Name__c, Record_Id__c, Change_Timestamp__c,
 *     Field_Name__c) is the composite primary key; it includes Field_Name__c so that
 *     every field change from a single transaction is preserved as its own row.
 *     Index budget is 100 characters: the DateTime counts as 3, so the text
 *     fields are 40 + 18 + 39.
 *   - finish() writes one extra archive row (Object Name "Archive Job") whose
 *     Batch_Run_Details__c long text summarizes the run: when it ran and in
 *     which time zone, who ran it (name, username, profile), which objects were
 *     considered, how many rows were archived for each object, and any failures.
 */
public with sharing class FieldHistoryArchiveBatch
    implements Database.Batchable<SObject>, Database.Stateful, Schedulable {

    /** Nightly schedule name. The config tab reads this from CronTrigger. */
    public static final String SCHEDULE_NAME = 'Field History Archive';
    /** Rows newer than this stay in Custom Field History when no other retention is saved. */
    public static final Integer DEFAULT_RETENTION_DAYS = 7;

    /** Only rows whose CreatedDate is older than this many days are archived. Null uses the saved value, then 7. */
    @TestVisible
    private Integer retentionDays;

    @TestVisible
    private Integer archivedCount = 0;
    @TestVisible
    private Integer failedCount = 0;

    /** Index values for the single summary row written when the batch finishes. */
    @TestVisible
    private static final String RUN_OBJECT_NAME = 'Archive Job';
    @TestVisible
    private static final String RUN_FIELD_NAME = 'Batch Run Details';
    private static final Integer MAX_FAILURE_LINES = 100;
    private static final Integer MAX_DETAILS_CHARS = 131000;

    @TestVisible
    private Datetime startedAt;
    @TestVisible
    private String timeZoneId;
    @TestVisible
    private String runnerName;
    @TestVisible
    private String runnerUsername;
    @TestVisible
    private String runnerProfile;
    @TestVisible
    private String skipReason;
    @TestVisible
    private String runDetails;
    @TestVisible
    private Set<String> objectsConsidered = new Set<String>();
    private Map<String, Integer> archivedByObject = new Map<String, Integer>();
    private Map<String, Integer> failedByObject = new Map<String, Integer>();
    private List<String> failedRecordLines = new List<String>();
    private Integer omittedFailureCount = 0;

    /** Test hook: when true the batch archives nothing, as if the job record is off. */
    @TestVisible
    private static Boolean forceJobDisabled = false;

    /** Test hook: when true, the batch runs even if the Archive_Job record is absent. */
    @TestVisible
    private static Boolean forceJobEnabled = false;

    /**
     * Test hook: when set, only these object names are archived.
     * Null reads Archive_Enabled__c. History tracking alone does not make an object eligible.
     */
    @TestVisible
    private static Set<String> forceArchiveObjects;

    public FieldHistoryArchiveBatch() {
        this(null);
    }

    public FieldHistoryArchiveBatch(Integer retentionDays) {
        this.retentionDays = retentionDays;
    }

    // ----- Schedulable entry point -------------------------------------
    public void execute(SchedulableContext sc) {
        if (!isArchiveJobEnabled()) {
            return;
        }
        Database.executeBatch(new FieldHistoryArchiveBatch(resolvedRetentionDays()), 200);
    }

    // ----- Batchable ---------------------------------------------------
    public Database.QueryLocator start(Database.BatchableContext bc) {
        captureRunner();
        Set<String> objectNames = resolveArchiveObjects();
        objectsConsidered.addAll(objectNames);
        if (!isArchiveJobEnabled() || objectNames.isEmpty()) {
            skipReason = !isArchiveJobEnabled()
                ? 'Archive job is turned off.'
                : 'No objects are selected for archive.';
            return Database.getQueryLocator(
                'SELECT Id FROM Custom_Field_History__c WHERE Id = null'
            );
        }

        Integer days = resolvedRetentionDays();
        Datetime cutoff = System.now().addDays(-days);
        String soql =
            'SELECT Id, Object_Name__c, Record_Id__c, Field_Name__c, Field_Type__c,' +
            ' Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,' +
            ' Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,' +
            ' Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,' +
            ' Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,' +
            ' Old_Reference_Value__c, New_Reference_Value__c, Operation__c, Changed_By__c,' +
            ' Change_Timestamp__c, Transaction_Id__c, CreatedDate' +
            ' FROM Custom_Field_History__c';
        List<String> filters = new List<String>{
            'CreatedDate < :cutoff',
            'Object_Name__c IN :objectNames'
        };
        if (!filters.isEmpty()) {
            soql += ' WHERE ' + String.join(filters, ' AND ');
        }
        return Database.getQueryLocator(soql);
    }

    public void execute(Database.BatchableContext bc, List<Custom_Field_History__c> scope) {
        if (scope == null || scope.isEmpty()) {
            return;
        }

        List<Custom_Field_History_Archive__b> archives = new List<Custom_Field_History_Archive__b>();
        for (Custom_Field_History__c r : scope) {
            archives.add(toArchive(r));
        }

        List<Custom_Field_History__c> toDelete = new List<Custom_Field_History__c>();

        if (Test.isRunningTest()) {
            // Big Object DML (insertImmediate) is not supported in Apex tests, so we
            // simulate full success to exercise the delete / storage-reclaim path.
            for (Custom_Field_History__c row : scope) {
                noteArchived(row.Object_Name__c);
            }
            toDelete.addAll(scope);
            archivedCount += scope.size();
        } else {
            List<Database.SaveResult> results = Database.insertImmediate(archives);
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    toDelete.add(scope[i]);
                    archivedCount++;
                    noteArchived(scope[i].Object_Name__c);
                } else {
                    List<String> messages = new List<String>();
                    for (Database.Error err : results[i].getErrors()) {
                        messages.add(err.getStatusCode() + ' - ' + err.getMessage());
                        System.debug(LoggingLevel.ERROR,
                            'FieldHistoryArchiveBatch failed to archive ' + scope[i].Id + ': ' +
                            err.getStatusCode() + ' - ' + err.getMessage());
                    }
                    noteFailure(
                        scope[i].Id,
                        scope[i].Object_Name__c,
                        String.join(messages, '; ')
                    );
                }
            }
        }

        if (!toDelete.isEmpty()) {
            // Hard delete so the storage is actually reclaimed (not just moved to the bin).
            Database.delete(toDelete, false);
            Database.emptyRecycleBin(toDelete);
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug(LoggingLevel.INFO,
            'FieldHistoryArchiveBatch complete. Archived=' + archivedCount +
            ', Failed=' + failedCount);
        saveRunDetails(bc);
    }

    /**
     * The Archive_Job record must exist and be on. History tracking does not turn archiving on.
     */
    @TestVisible
    private static Boolean isArchiveJobEnabled() {
        if (forceJobDisabled == true) {
            return false;
        }
        if (forceJobEnabled == true) {
            return true;
        }
        Field_History_Config__mdt job = jobRecord(loadConfigs());
        return job != null && job.Object_Enabled__c != false;
    }

    /** Objects whose sentinel has Archive_Enabled__c. An empty set archives nothing. */
    private static Set<String> resolveArchiveObjects() {
        if (forceArchiveObjects != null) {
            return forceArchiveObjects;
        }
        Set<String> names = new Set<String>();
        for (Field_History_Config__mdt cfg : loadConfigs()) {
            if (cfg == null || String.isBlank(cfg.Object_API_Name__c)) {
                continue;
            }
            if (cfg.Object_API_Name__c.equalsIgnoreCase(FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT)) {
                continue;
            }
            if (FieldHistoryConfigProvider.isSentinel(cfg) && cfg.Archive_Enabled__c == true) {
                names.add(cfg.Object_API_Name__c);
            }
        }
        return names;
    }

    /** Constructor value wins, including 0 (archive everything already saved). Then the Archive_Job record, then 7 days. */
    private Integer resolvedRetentionDays() {
        if (this.retentionDays != null && this.retentionDays >= 0) {
            return this.retentionDays;
        }
        Field_History_Config__mdt job = jobRecord(loadConfigs());
        if (job != null && job.Retention_Days__c != null && job.Retention_Days__c > 0) {
            return Integer.valueOf(job.Retention_Days__c);
        }
        return DEFAULT_RETENTION_DAYS;
    }

    private static List<Field_History_Config__mdt> loadConfigs() {
        return [
            SELECT Object_API_Name__c, Field_API_Name__c, Object_Enabled__c,
                   Archive_Enabled__c, Retention_Days__c
            FROM Field_History_Config__mdt
        ];
    }

    private static Field_History_Config__mdt jobRecord(List<Field_History_Config__mdt> configs) {
        for (Field_History_Config__mdt cfg : configs) {
            if (cfg != null
                && cfg.Object_API_Name__c != null
                && cfg.Object_API_Name__c.equalsIgnoreCase(FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT)
                && FieldHistoryConfigProvider.isSentinel(cfg)) {
                return cfg;
            }
        }
        return null;
    }

    /** Who started this transaction, and the time zone their clock uses. */
    @TestVisible
    private void captureRunner() {
        startedAt = System.now();
        timeZoneId = UserInfo.getTimeZone().getID();
        runnerName = UserInfo.getName();
        runnerUsername = UserInfo.getUserName();
        runnerProfile = 'Unknown';
        List<User> runners = [
            SELECT Profile.Name
            FROM User
            WHERE Id = :UserInfo.getUserId()
            LIMIT 1
        ];
        if (!runners.isEmpty() && runners[0].Profile != null && String.isNotBlank(runners[0].Profile.Name)) {
            runnerProfile = runners[0].Profile.Name;
        }
    }

    @TestVisible
    private void noteArchived(String objectName) {
        String name = String.isBlank(objectName) ? 'Unknown' : objectName;
        Integer current = archivedByObject.containsKey(name) ? archivedByObject.get(name) : 0;
        archivedByObject.put(name, current + 1);
    }

    @TestVisible
    private void noteFailure(Id recordId, String objectName, String message) {
        failedCount++;
        String name = String.isBlank(objectName) ? 'Unknown' : objectName;
        Integer current = failedByObject.containsKey(name) ? failedByObject.get(name) : 0;
        failedByObject.put(name, current + 1);
        String line = (recordId == null ? 'unknown' : String.valueOf(recordId)) +
            ' (' + name + '): ' + (String.isBlank(message) ? 'Unknown error' : message);
        if (line.length() > 500) {
            line = line.substring(0, 500);
        }
        if (failedRecordLines.size() < MAX_FAILURE_LINES) {
            failedRecordLines.add(line);
        } else {
            omittedFailureCount++;
        }
    }

    /**
     * Plain-text summary stored on the Archive Job row. Counts include every
     * object the job considered, including objects that had nothing to archive.
     */
    @TestVisible
    private String buildRunDetails() {
        List<String> lines = new List<String>();
        Datetime ranAt = startedAt == null ? System.now() : startedAt;
        String zone = String.isBlank(timeZoneId) ? UserInfo.getTimeZone().getID() : timeZoneId;
        lines.add('Run at: ' + ranAt.format('yyyy-MM-dd HH:mm:ss z', zone) + ' (' + zone + ')');
        lines.add('Ran by: ' + blankToUnknown(runnerName));
        lines.add('Username: ' + blankToUnknown(runnerUsername));
        lines.add('Profile: ' + blankToUnknown(runnerProfile));

        List<String> objectNames = new List<String>(objectsConsidered);
        objectNames.sort();
        lines.add(
            'Objects considered (' + objectNames.size() + '): ' +
            (objectNames.isEmpty() ? 'none' : String.join(objectNames, ', '))
        );
        if (String.isNotBlank(skipReason)) {
            lines.add(skipReason);
        }

        Set<String> counted = new Set<String>();
        counted.addAll(objectNames);
        counted.addAll(archivedByObject.keySet());
        counted.addAll(failedByObject.keySet());
        List<String> countedNames = new List<String>(counted);
        countedNames.sort();
        lines.add('Records by object:');
        if (countedNames.isEmpty()) {
            lines.add('none');
        } else {
            for (String name : countedNames) {
                Integer archived = archivedByObject.containsKey(name) ? archivedByObject.get(name) : 0;
                Integer failed = failedByObject.containsKey(name) ? failedByObject.get(name) : 0;
                lines.add(name + ': ' + archived + ' archived, ' + failed + ' failed');
            }
        }

        if (failedRecordLines.isEmpty()) {
            lines.add('Failed records: none');
        } else {
            lines.add('Failed records (' + failedCount + '):');
            lines.addAll(failedRecordLines);
            if (omittedFailureCount > 0) {
                lines.add(omittedFailureCount + ' more not listed.');
            }
        }

        String text = String.join(lines, '\n');
        return text.length() > MAX_DETAILS_CHARS ? text.substring(0, MAX_DETAILS_CHARS) : text;
    }

    private static String blankToUnknown(String value) {
        return String.isBlank(value) ? 'Unknown' : value;
    }

    /** One big-object row for this run. Query it with Object_Name__c = 'Archive Job'. */
    private void saveRunDetails(Database.BatchableContext bc) {
        runDetails = buildRunDetails();
        System.debug(LoggingLevel.INFO, 'FieldHistoryArchiveBatch run details\n' + runDetails);
        if (Test.isRunningTest()) {
            return;
        }
        Id jobId = bc == null ? null : bc.getJobId();
        String recordKey = jobId == null ? null : String.valueOf(jobId);
        if (String.isBlank(recordKey)) {
            return;
        }
        Custom_Field_History_Archive__b summary = new Custom_Field_History_Archive__b(
            Object_Name__c = RUN_OBJECT_NAME,
            Record_Id__c = recordKey,
            Field_Name__c = RUN_FIELD_NAME,
            Change_Timestamp__c = startedAt == null ? System.now() : startedAt,
            Batch_Run_Details__c = runDetails
        );
        List<Database.SaveResult> results = Database.insertImmediate(
            new List<Custom_Field_History_Archive__b>{ summary }
        );
        if (results.isEmpty() || results[0].isSuccess()) {
            return;
        }
        for (Database.Error err : results[0].getErrors()) {
            System.debug(LoggingLevel.ERROR,
                'FieldHistoryArchiveBatch failed to save run details: ' +
                err.getStatusCode() + ' - ' + err.getMessage());
        }
    }

    /** Maps a source audit row to its Big Object archive counterpart. */
    @TestVisible
    private static Custom_Field_History_Archive__b toArchive(Custom_Field_History__c r) {
        // Change_Timestamp__c is an index (required) field; fall back to CreatedDate
        // on the rare chance the source value is null so the archive write still succeeds.
        Datetime changeTs = r.Change_Timestamp__c != null ? r.Change_Timestamp__c : r.CreatedDate;
        return new Custom_Field_History_Archive__b(
            Object_Name__c = r.Object_Name__c,
            Record_Id__c = r.Record_Id__c,
            Field_Name__c = r.Field_Name__c,
            Field_Type__c = r.Field_Type__c,
            Change_Timestamp__c = changeTs,
            Operation__c = r.Operation__c,
            Changed_By__c = r.Changed_By__c == null ? null : String.valueOf(r.Changed_By__c),
            Transaction_Id__c = r.Transaction_Id__c,
            Original_Created_Date__c = r.CreatedDate,
            Old_Text_Value__c = r.Old_Text_Value__c,
            New_Text_Value__c = r.New_Text_Value__c,
            Old_Long_Text_Value__c = r.Old_Long_Text_Value__c,
            New_Long_Text_Value__c = r.New_Long_Text_Value__c,
            Old_Number_Value__c = r.Old_Number_Value__c,
            New_Number_Value__c = r.New_Number_Value__c,
            Old_Currency_Value__c = r.Old_Currency_Value__c,
            New_Currency_Value__c = r.New_Currency_Value__c,
            Old_Picklist_Value__c = r.Old_Picklist_Value__c,
            New_Picklist_Value__c = r.New_Picklist_Value__c,
            Old_Date_Value__c = FieldHistoryValueMapper.dateForArchive(r.Old_Date_Value__c),
            New_Date_Value__c = FieldHistoryValueMapper.dateForArchive(r.New_Date_Value__c),
            Old_DateTime_Value__c = r.Old_DateTime_Value__c,
            New_DateTime_Value__c = r.New_DateTime_Value__c,
            Old_Boolean_Value__c = FieldHistoryValueMapper.booleanForArchive(
                r, r.Old_Boolean_Value__c, r.Operation__c == 'Create' || r.Operation__c == 'Undelete'
            ),
            New_Boolean_Value__c = FieldHistoryValueMapper.booleanForArchive(
                r, r.New_Boolean_Value__c, r.Operation__c == 'Delete'
            ),
            Old_Reference_Value__c = r.Old_Reference_Value__c,
            New_Reference_Value__c = r.New_Reference_Value__c
        );
    }
}
