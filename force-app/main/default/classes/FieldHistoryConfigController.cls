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
        public FieldOption(String label, String value, String type) {
            this.label = label;
            this.value = value;
            this.type = type;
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
                    String.valueOf(dfr.getType())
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
                   Field_Type__c, Object_Enabled__c, Track_On_Create__c, Track_On_Update__c,
                   Track_On_Delete__c, Track_On_Undelete__c, Active__c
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
