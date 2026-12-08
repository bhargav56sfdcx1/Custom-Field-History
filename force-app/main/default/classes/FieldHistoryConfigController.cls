/**
 * Apex controller for the fieldHistoryConfig LWC.
 *
 * Exposes read helpers (trackable objects, object fields, existing config) and a
 * save method that persists Field_History_Config__mdt records through the
 * Metadata API — including the per-object sentinel row (Field_API_Name__c = '*')
 * that carries Object_Enabled__c as the object-level kill switch.
 */
public with sharing class FieldHistoryConfigController {

    /** Object suffixes that should never be offered for tracking. */
    private static final Set<String> EXCLUDED_SUFFIXES = new Set<String>{
        '__mdt', '__e', '__x', '__history', '__share', '__feed', '__tag',
        '__changeevent', '__b'
    };
    private static final String ACTION_EXCLUDE = 'Exclude';

    /** Lets tests supply Field History Object rows without deployed custom metadata. */
    @TestVisible
    private static List<Field_History_Object__mdt> objectListOverride;

    // ---------------------------------------------------------------------
    // DTOs
    // ---------------------------------------------------------------------
    public class SelectOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public SelectOption(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    public class FieldOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        @AuraEnabled public String type;
        /** True when Salesforce field history already tracks this field. */
        @AuraEnabled public Boolean standardHistory;
        public FieldOption(String label, String value, String type, Boolean standardHistory) {
            this.label = label;
            this.value = value;
            this.type = type;
            this.standardHistory = standardHistory;
        }
    }

    public class ConfigWrapper {
        @AuraEnabled public String developerName;
        @AuraEnabled public String masterLabel;
        @AuraEnabled public String objectApiName;
        @AuraEnabled public String fieldApiName;
        @AuraEnabled public String fieldType;
        @AuraEnabled public Boolean trackOnCreate;
        @AuraEnabled public Boolean trackOnUpdate;
        @AuraEnabled public Boolean trackOnDelete;
        @AuraEnabled public Boolean trackOnUndelete;
        @AuraEnabled public Boolean active;
        @AuraEnabled public Boolean objectEnabled;
        @AuraEnabled public Boolean archiveEnabled;
        @AuraEnabled public Boolean isObjectSentinel;
    }

    private class ObjectListRules {
        Set<String> included = new Set<String>();
        Set<String> excluded = new Set<String>();
    }

    private class SelectOptionComparator implements Comparator<SelectOption> {
        public Integer compare(SelectOption a, SelectOption b) {
            return a.label.toLowerCase().compareTo(b.label.toLowerCase());
        }
    }

    private class FieldOptionComparator implements Comparator<FieldOption> {
        public Integer compare(FieldOption a, FieldOption b) {
            return a.label.toLowerCase().compareTo(b.label.toLowerCase());
        }
    }

    // ---------------------------------------------------------------------
    // Reads
    // ---------------------------------------------------------------------

    /**
     * Objects offered for configuration. Custom objects are included unless an
     * active Field History Object row excludes them. Standard objects appear
     * only when an active Include row names them.
     */
    @AuraEnabled(cacheable=true)
    public static List<SelectOption> getTrackableObjects() {
        List<SelectOption> options = new List<SelectOption>();
        try {
            ObjectListRules rules = loadObjectListRules();
            for (Schema.SObjectType sot : Schema.getGlobalDescribe().values()) {
                Schema.DescribeSObjectResult dsr = sot.getDescribe();
                if (!isTrackableObject(dsr, rules)) {
                    continue;
                }
                options.add(new SelectOption(dsr.getLabel() + ' (' + dsr.getName() + ')', dsr.getName()));
            }
            options.sort(new SelectOptionComparator());
        } catch (Exception e) {
            throw newAuraException(e);
        }
        return options;
    }

    /**
     * Objects that have at least one active field row in Field_History_Config__mdt
     * and are not switched off by the object sentinel. Used by the history filters.
     */
    @AuraEnabled(cacheable=true)
    public static List<SelectOption> getConfiguredObjects() {
        List<SelectOption> options = new List<SelectOption>();
        try {
            Map<String, Schema.SObjectType> describe = Schema.getGlobalDescribe();
            Set<String> seen = new Set<String>();
            for (Field_History_Config__mdt cfg : FieldHistoryConfigProvider.getActiveConfigs()) {
                String apiName = cfg.Object_API_Name__c.trim();
                if (!seen.add(apiName.toLowerCase())) {
                    continue;
                }
                if (!FieldHistoryConfigProvider.isObjectEnabled(apiName)) {
                    continue;
                }
                Schema.SObjectType sot = describe.get(apiName);
                String label = sot == null ? apiName : sot.getDescribe().getLabel();
                options.add(new SelectOption(label + ' (' + apiName + ')', apiName));
            }
            options.sort(new SelectOptionComparator());
        } catch (Exception e) {
            throw newAuraException(e);
        }
        return options;
    }

    /** Returns the trackable fields for a given object, sorted by label. */
    @AuraEnabled(cacheable=true)
    public static List<FieldOption> getObjectFields(String objectApiName) {
        List<FieldOption> options = new List<FieldOption>();
        try {
            if (String.isBlank(objectApiName)) {
                return options;
            }
            Schema.SObjectType sot = Schema.getGlobalDescribe().get(objectApiName);
            if (sot == null) {
                throw new FieldHistoryException('Unknown object: ' + objectApiName);
            }
            Set<String> standardHistory = standardHistoryFieldNames(objectApiName);
            for (Schema.SObjectField f : sot.getDescribe().fields.getMap().values()) {
                Schema.DescribeFieldResult dfr = f.getDescribe();
                if (!dfr.isAccessible()) {
                    continue;
                }
                // Reserve '*' for the object-level sentinel; never offer it as a field.
                if (FieldHistoryConfigProvider.isSentinelField(dfr.getName())) {
                    continue;
                }
                // Long text and rich text blow the history payload and are not offered.
                if (dfr.getType() == Schema.DisplayType.TEXTAREA) {
                    continue;
                }
                // Platform system fields (Id, audit fields, last viewed/referenced) are not useful history.
                if (FieldHistoryConfigProvider.isSystemField(dfr.getName())) {
                    continue;
                }
                options.add(new FieldOption(
                    dfr.getLabel() + ' (' + dfr.getName() + ')',
                    dfr.getName(),
                    String.valueOf(dfr.getType()),
                    standardHistory.contains(dfr.getName().toLowerCase())
                ));
            }
            options.sort(new FieldOptionComparator());
        } catch (Exception e) {
            throw newAuraException(e);
        }
        return options;
    }

    /**
     * Returns all existing configuration records including object sentinels
     * (fieldApiName = '*') so the LWC can drive the object-level toggle.
     */
    @AuraEnabled(cacheable=true)
    public static List<ConfigWrapper> getExistingConfigs() {
        List<ConfigWrapper> wrappers = new List<ConfigWrapper>();
        for (Field_History_Config__mdt cfg : [
            SELECT DeveloperName, MasterLabel, Object_API_Name__c, Field_API_Name__c,
                   Field_Type__c, Object_Enabled__c, Archive_Enabled__c, Track_On_Create__c,
                   Track_On_Update__c, Track_On_Delete__c, Track_On_Undelete__c, Active__c
            FROM Field_History_Config__mdt
            ORDER BY Object_API_Name__c, Field_API_Name__c
        ]) {
            wrappers.add(toWrapper(cfg));
        }
        return wrappers;
    }

    // ---------------------------------------------------------------------
    // Write (Metadata API)
    // ---------------------------------------------------------------------

    /**
     * Creates/updates Field_History_Config__mdt records (field rows and/or
     * object sentinels) and returns the async deployment job id.
     */
    @AuraEnabled
    public static Id saveConfigs(String configsJson) {
        try {
            List<ConfigWrapper> configs =
                (List<ConfigWrapper>) JSON.deserialize(configsJson, List<ConfigWrapper>.class);
            if (configs == null || configs.isEmpty()) {
                throw new FieldHistoryException('No configuration rows were provided to save.');
            }
            validateEnabledObjectsHaveAField(configs);
            validateNotAlreadyInStandardHistory(configs);

            Metadata.DeployContainer container = new Metadata.DeployContainer();
            for (ConfigWrapper w : configs) {
                container.addMetadata(toMetadataRecord(w));
            }

            // enqueueDeployment cannot run in a test context - short-circuit safely.
            if (Test.isRunningTest()) {
                return null;
            }
            return Metadata.Operations.enqueueDeployment(container, new FieldHistoryMetadataDeployCallback());
        } catch (Exception e) {
            throw newAuraException(e);
        }
    }

    /**
     * Deletes one Field_History_Config__mdt record by its DeveloperName.
     * Apex metadata deploy can create and update records, so deletion goes
     * through the Metadata API deleteMetadata call.
     */
    @AuraEnabled
    public static void deleteConfig(String developerName) {
        try {
            if (String.isBlank(developerName) || !Pattern.matches('[A-Za-z][A-Za-z0-9_]{0,39}', developerName.trim())) {
                throw new FieldHistoryException('A saved field configuration is required to delete.');
            }
            String fullName = 'Field_History_Config.' + developerName.trim();
            HttpRequest request = new HttpRequest();
            request.setEndpoint(URL.getOrgDomainUrl().toExternalForm() + '/services/Soap/m/62.0');
            request.setMethod('POST');
            request.setHeader('Content-Type', 'text/xml; charset=UTF-8');
            request.setHeader('SOAPAction', '""');
            request.setTimeout(120000);
            request.setBody(
                '<?xml version="1.0" encoding="UTF-8"?>' +
                '<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:met="http://soap.sforce.com/2006/04/metadata">' +
                '<soapenv:Header><met:SessionHeader><met:sessionId>' + xmlEscape(apiSessionId()) + '</met:sessionId></met:SessionHeader></soapenv:Header>' +
                '<soapenv:Body><met:deleteMetadata><met:type>CustomMetadata</met:type>' +
                '<met:fullNames>' + fullName + '</met:fullNames>' +
                '</met:deleteMetadata></soapenv:Body></soapenv:Envelope>'
            );
            HttpResponse response = new Http().send(request);
            String body = response.getBody() == null ? '' : response.getBody();
            if (response.getStatusCode() != 200 || !body.contains('<success>true</success>')) {
                throw new FieldHistoryException(metadataFault(body, response.getStatus()));
            }
        } catch (Exception e) {
            throw newAuraException(e);
        }
    }

    // Lightning UserInfo.getSessionId() is rejected by the Metadata API
    // (INVALID_SESSION_ID). The Visualforce page returns an API session.
    @TestVisible
    private static String apiSessionId() {
        if (Test.isRunningTest()) {
            return UserInfo.getSessionId();
        }
        String content = Page.FieldHistoryApiSession.getContent().toString();
        Integer start = content.indexOf('SESSION_START');
        Integer endAt = content.indexOf('SESSION_END');
        if (start < 0 || endAt <= start) {
            throw new FieldHistoryException('The metadata delete could not get an API session.');
        }
        String sessionId = content.substring(start + 'SESSION_START'.length(), endAt).trim();
        if (String.isBlank(sessionId)) {
            throw new FieldHistoryException('The metadata delete could not get an API session.');
        }
        return sessionId;
    }

    private static String xmlEscape(String value) {
        if (value == null) {
            return '';
        }
        return value.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;');
    }

    private static String metadataFault(String body, String status) {
        String message = xmlValue(body, 'faultstring');
        if (String.isBlank(message)) {
            message = xmlValue(body, 'message');
        }
        if (String.isBlank(message)) {
            message = 'The metadata record could not be deleted. ' + status;
        }
        return message;
    }

    private static String xmlValue(String body, String tag) {
        String open = '<' + tag + '>';
        String close = '</' + tag + '>';
        Integer start = body == null ? -1 : body.indexOf(open);
        if (start < 0) {
            return null;
        }
        start += open.length();
        Integer endAt = body.indexOf(close, start);
        return endAt < 0 ? null : body.substring(start, endAt);
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------
    private static ObjectListRules loadObjectListRules() {
        ObjectListRules rules = new ObjectListRules();
        List<Field_History_Object__mdt> rows = objectListOverride != null
            ? objectListOverride
            : [
                SELECT Object_API_Name__c, Action__c
                FROM Field_History_Object__mdt
                WHERE Active__c = true
                AND Object_API_Name__c != null
            ];
        for (Field_History_Object__mdt row : rows) {
            if (String.isBlank(row.Object_API_Name__c)) {
                continue;
            }
            // The query already drops inactive rows. Override rows must be checked here.
            if (objectListOverride != null && row.Active__c == false) {
                continue;
            }
            String name = row.Object_API_Name__c.trim().toLowerCase();
            if (row.Action__c == ACTION_EXCLUDE) {
                rules.excluded.add(name);
            } else {
                rules.included.add(name);
            }
        }
        return rules;
    }

    private static Boolean isTrackableObject(Schema.DescribeSObjectResult dsr, ObjectListRules rules) {
        if (!dsr.isAccessible() || !dsr.isQueryable()) {
            return false;
        }
        // Only objects that can actually be modified are worth tracking.
        if (!dsr.isCreateable() && !dsr.isUpdateable()) {
            return false;
        }
        if (dsr.isCustomSetting()) {
            return false;
        }
        String name = dsr.getName().toLowerCase();
        for (String suffix : EXCLUDED_SUFFIXES) {
            if (name.endsWith(suffix)) {
                return false;
            }
        }
        if (rules.excluded.contains(name)) {
            return false;
        }
        // Custom objects are on by default. Standard objects need an Include row.
        return dsr.isCustom() || rules.included.contains(name);
    }

    private static Boolean isLongTextField(String objectApiName, String fieldApiName) {
        if (String.isBlank(objectApiName) || String.isBlank(fieldApiName)) {
            return false;
        }
        Schema.SObjectType sot = Schema.getGlobalDescribe().get(objectApiName);
        if (sot == null) {
            return false;
        }
        Schema.SObjectField field = sot.getDescribe().fields.getMap().get(fieldApiName.toLowerCase());
        return field != null && field.getDescribe().getType() == Schema.DisplayType.TEXTAREA;
    }

    private static ConfigWrapper toWrapper(Field_History_Config__mdt cfg) {
        ConfigWrapper w = new ConfigWrapper();
        w.developerName = cfg.DeveloperName;
        w.masterLabel = cfg.MasterLabel;
        w.objectApiName = cfg.Object_API_Name__c;
        w.fieldApiName = cfg.Field_API_Name__c;
        w.fieldType = cfg.Field_Type__c;
        w.trackOnCreate = cfg.Track_On_Create__c;
        w.trackOnUpdate = cfg.Track_On_Update__c;
        w.trackOnDelete = cfg.Track_On_Delete__c;
        w.trackOnUndelete = cfg.Track_On_Undelete__c;
        w.active = cfg.Active__c;
        w.objectEnabled = cfg.Object_Enabled__c != false;
        w.archiveEnabled = cfg.Archive_Enabled__c == true;
        w.isObjectSentinel = FieldHistoryConfigProvider.isSentinel(cfg);
        return w;
    }

    private static Metadata.CustomMetadata toMetadataRecord(ConfigWrapper w) {
        if (String.isBlank(w.objectApiName)) {
            throw new FieldHistoryException('Object API Name is required.');
        }
        Boolean sentinel = w.isObjectSentinel == true
            || FieldHistoryConfigProvider.isSentinelField(w.fieldApiName);
        if (!sentinel && String.isBlank(w.fieldApiName)) {
            throw new FieldHistoryException('Object API Name and Field API Name are required.');
        }
        if (!sentinel && isLongTextField(w.objectApiName, w.fieldApiName)) {
            throw new FieldHistoryException(
                w.objectApiName + '.' + w.fieldApiName + ' is a long text field and cannot be tracked.'
            );
        }
        if (!sentinel && w.active != false && isStandardHistoryEnabled(w.objectApiName, w.fieldApiName)) {
            throw new FieldHistoryException(
                w.objectApiName + '.' + w.fieldApiName +
                ' is already tracked by Salesforce field history. Turn that off before adding it to the custom audit trail.'
            );
        }
        if (!sentinel && FieldHistoryConfigProvider.isSystemField(w.fieldApiName)) {
            throw new FieldHistoryException(
                w.objectApiName + '.' + w.fieldApiName + ' is a system field and cannot be tracked.'
            );
        }
        if (!sentinel && FieldHistoryConfigProvider.isSentinelField(w.fieldApiName)) {
            throw new FieldHistoryException(
                'Field API Name "*" is reserved for the object-level enablement row.'
            );
        }

        String fieldApiName = sentinel
            ? FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD
            : w.fieldApiName;
        String fieldForDevName = sentinel ? 'OBJECT' : fieldApiName;
        String devName = String.isNotBlank(w.developerName)
            ? w.developerName
            : buildDeveloperName(w.objectApiName, fieldForDevName);
        String label = String.isNotBlank(w.masterLabel)
            ? w.masterLabel
            : (sentinel ? (w.objectApiName + ' Object') : (w.objectApiName + ' ' + fieldApiName));
        if (label.length() > 40) {
            label = label.substring(0, 40);
        }

        Metadata.CustomMetadata cm = new Metadata.CustomMetadata();
        cm.fullName = 'Field_History_Config.' + devName;
        cm.label = label;
        cm.values = new List<Metadata.CustomMetadataValue>();
        cm.values.add(field('Object_API_Name__c', w.objectApiName));
        cm.values.add(field('Field_API_Name__c', fieldApiName));
        if (!sentinel && String.isNotBlank(w.fieldType)) {
            cm.values.add(field('Field_Type__c', w.fieldType));
        }
        cm.values.add(field('Object_Enabled__c', sentinel ? boolOrTrue(w.objectEnabled) : true));
        if (sentinel) {
            cm.values.add(field('Archive_Enabled__c', w.archiveEnabled == true));
        }
        cm.values.add(field('Track_On_Create__c', sentinel ? false : boolOrTrue(w.trackOnCreate)));
        cm.values.add(field('Track_On_Update__c', sentinel ? false : boolOrTrue(w.trackOnUpdate)));
        cm.values.add(field('Track_On_Delete__c', sentinel ? false : boolOrTrue(w.trackOnDelete)));
        cm.values.add(field('Track_On_Undelete__c', sentinel ? false : boolOrTrue(w.trackOnUndelete)));
        cm.values.add(field('Active__c', sentinel ? true : boolOrTrue(w.active)));
        return cm;
    }

    private static Metadata.CustomMetadataValue field(String name, Object value) {
        Metadata.CustomMetadataValue v = new Metadata.CustomMetadataValue();
        v.field = name;
        v.value = value;
        return v;
    }

    private static Boolean boolOrTrue(Boolean value) {
        return value == null ? true : value;
    }

    /**
     * A field already written to AccountHistory, ContactHistory, or the object's
     * standard history object should not also be stored on Custom_Field_History__c.
     */
    private static Map<String, Set<String>> standardHistoryCache = new Map<String, Set<String>>();

    @TestVisible
    private static Boolean isStandardHistoryEnabled(String objectApiName, String fieldApiName) {
        if (String.isBlank(objectApiName) || String.isBlank(fieldApiName)) {
            return false;
        }
        return standardHistoryFieldNames(objectApiName).contains(fieldApiName.trim().toLowerCase());
    }

    /** Field API names, lowercased, that Salesforce already writes to the object's history. */
    private static Set<String> standardHistoryFieldNames(String objectApiName) {
        String key = objectApiName.trim().toLowerCase();
        if (standardHistoryCache.containsKey(key)) {
            return standardHistoryCache.get(key);
        }
        Set<String> names = new Set<String>();
        for (FieldDefinition field : [
            SELECT QualifiedApiName, IsFieldHistoryTracked
            FROM FieldDefinition
            WHERE EntityDefinition.QualifiedApiName = :objectApiName
        ]) {
            if (field.IsFieldHistoryTracked != true || String.isBlank(field.QualifiedApiName)) {
                continue;
            }
            String apiName = field.QualifiedApiName.trim();
            names.add(apiName.toLowerCase());
            if (apiName.contains('.')) {
                names.add(apiName.substringAfterLast('.').toLowerCase());
            }
        }
        standardHistoryCache.put(key, names);
        return names;
    }

    private static void validateNotAlreadyInStandardHistory(List<ConfigWrapper> configs) {
        List<String> blocked = new List<String>();
        for (ConfigWrapper w : configs) {
            if (w == null || w.active == false || String.isBlank(w.objectApiName) || String.isBlank(w.fieldApiName)) {
                continue;
            }
            if (w.isObjectSentinel == true || FieldHistoryConfigProvider.isSentinelField(w.fieldApiName)) {
                continue;
            }
            if (isStandardHistoryEnabled(w.objectApiName, w.fieldApiName)) {
                blocked.add(w.objectApiName.trim() + '.' + w.fieldApiName.trim());
            }
        }
        if (blocked.isEmpty()) {
            return;
        }
        blocked.sort();
        throw new FieldHistoryException(
            'Salesforce field history is already enabled for ' + String.join(blocked, ', ') +
            '. Remove those fields from the custom audit trail.'
        );
    }

    /**
     * An enabled object sentinel captures nothing unless at least one field row is active.
     * A stopped object may be saved with no fields.
     */
    private static void validateEnabledObjectsHaveAField(List<ConfigWrapper> configs) {
        Map<String, String> enabledNames = new Map<String, String>();
        Set<String> withActiveField = new Set<String>();
        for (ConfigWrapper w : configs) {
            if (w == null || String.isBlank(w.objectApiName)) {
                continue;
            }
            if (w.objectApiName.equalsIgnoreCase(FieldHistoryConfigProvider.ARCHIVE_JOB_OBJECT)) {
                continue;
            }
            String key = w.objectApiName.trim().toLowerCase();
            Boolean sentinel = w.isObjectSentinel == true
                || FieldHistoryConfigProvider.isSentinelField(w.fieldApiName);
            if (sentinel) {
                if (w.objectEnabled != false) {
                    enabledNames.put(key, w.objectApiName.trim());
                }
            } else if (w.active != false && String.isNotBlank(w.fieldApiName)) {
                withActiveField.add(key);
            }
        }

        List<String> missing = new List<String>();
        for (String key : enabledNames.keySet()) {
            if (!withActiveField.contains(key)) {
                missing.add(enabledNames.get(key));
            }
        }
        if (missing.isEmpty()) {
            return;
        }
        missing.sort();
        throw new FieldHistoryException(
            'Audit trail is enabled for ' + String.join(missing, ', ') +
            '. Select at least one field before saving.'
        );
    }

    /** Builds a valid, deterministic CMDT DeveloperName from object + field. */
    @TestVisible
    private static String buildDeveloperName(String objectApiName, String fieldApiName) {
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

    private static AuraHandledException newAuraException(Exception e) {
        AuraHandledException ex = new AuraHandledException(e.getMessage());
        ex.setMessage(e.getMessage());
        return ex;
    }

}
