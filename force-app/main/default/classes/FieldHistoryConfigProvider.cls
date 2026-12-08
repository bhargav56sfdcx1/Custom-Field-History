/**
 * Central, cached accessor for the Field_History_Config__mdt custom metadata.
 *
 * The metadata drives *what* the framework tracks: for every object it exposes
 * the set of fields that should be captured per DML operation (create, update,
 * delete, undelete). An optional per-object sentinel row (Field_API_Name__c = '*')
 * with Object_Enabled__c = false acts as a kill switch that stops all tracking
 * for that object while leaving field-level rows intact.
 *
 * Results are cached for the life of the transaction so the generic trigger
 * service never issues repeated metadata queries.
 */
public with sharing class FieldHistoryConfigProvider {

    /** Sentinel Field_API_Name__c value that marks an object-level master switch row. */
    public static final String OBJECT_SENTINEL_FIELD = '*';

    /**
     * Reserved Object_API_Name__c on Field_History_Config__mdt. That one record
     * turns the Big Object archive job on or off. It is not a tracked object.
     */
    public static final String ARCHIVE_JOB_OBJECT = 'Archive_Job';

    /**
     * Read-only system fields from the Object Reference. They are maintained by
     * the platform on every save or view, so they are not offered for history.
     * https://developer.salesforce.com/docs/atlas.en-us.object_reference.meta/object_reference/system_fields.htm
     */
    private static final Set<String> SYSTEM_FIELDS = new Set<String>{
        'id',
        'isdeleted',
        'createdbyid',
        'createddate',
        'lastmodifiedbyid',
        'lastmodifieddate',
        'systemmodstamp',
        'lastreferenceddate',
        'lastvieweddate'
    };

    /** Allows tests to inject configuration without depending on deployed CMDT records. */
    @TestVisible
    private static List<Field_History_Config__mdt> configOverride;

    private static Map<String, ObjectHistoryConfig> cache;
    private static Set<String> disabledObjects;

    /**
     * Per-object view of the tracking configuration. Each set contains the API
     * names of the fields that must be captured for the matching operation.
     */
    public class ObjectHistoryConfig {
        public Set<String> createFields = new Set<String>();
        public Set<String> updateFields = new Set<String>();
        public Set<String> deleteFields = new Set<String>();
        public Set<String> undeleteFields = new Set<String>();
        public Set<String> allFields = new Set<String>();
        /** Source display type keyed by field API name (lower case). */
        public Map<String, String> fieldTypes = new Map<String, String>();
    }

    /**
     * Returns every configuration record (field rows and object sentinels).
     * In test context the injected override (if any) is returned so the suite
     * is deterministic.
     */
    public static List<Field_History_Config__mdt> getAllConfigs() {
        if (configOverride != null) {
            return configOverride;
        }
        return [
            SELECT DeveloperName, Object_API_Name__c, Field_API_Name__c, Field_Type__c,
                   Object_Enabled__c, Track_On_Create__c, Track_On_Update__c,
                   Track_On_Delete__c, Track_On_Undelete__c, Active__c
            FROM Field_History_Config__mdt
        ];
    }

    /**
     * Returns active field-level configuration rows only (excludes sentinels and
     * inactive field rows). Kept for callers that need the field list.
     */
    public static List<Field_History_Config__mdt> getActiveConfigs() {
        List<Field_History_Config__mdt> active = new List<Field_History_Config__mdt>();
        for (Field_History_Config__mdt cfg : getAllConfigs()) {
            if (isSentinel(cfg) || cfg.Active__c != true) {
                continue;
            }
            if (String.isBlank(cfg.Object_API_Name__c) || String.isBlank(cfg.Field_API_Name__c)) {
                continue;
            }
            active.add(cfg);
        }
        return active;
    }

    /**
     * Returns the compiled tracking configuration for a single object, or null when
     * the object is disabled, unconfigured, or has no active field rows.
     */
    public static ObjectHistoryConfig getObjectConfig(String objectApiName) {
        if (String.isBlank(objectApiName)) {
            return null;
        }
        ensureCache();
        if (!isObjectEnabled(objectApiName)) {
            return null;
        }
        return cache.get(objectApiName.toLowerCase());
    }

    /**
     * Stored display type for a configured field, or null when the config row
     * has no type yet. Callers fall back to a describe in that case.
     */
    public static String getFieldType(String objectApiName, String fieldApiName) {
        ObjectHistoryConfig cfg = getObjectConfig(objectApiName);
        if (cfg == null || String.isBlank(fieldApiName)) {
            return null;
        }
        return cfg.fieldTypes.get(fieldApiName.toLowerCase());
    }

    /**
     * True when the object is not killed by an Object_Enabled__c = false sentinel.
     * Objects with no sentinel are treated as enabled (field rows alone control tracking).
     */
    public static Boolean isObjectEnabled(String objectApiName) {
        if (String.isBlank(objectApiName)) {
            return false;
        }
        ensureCache();
        return !disabledObjects.contains(objectApiName.toLowerCase());
    }

    public static Boolean isObjectTracked(String objectApiName) {
        return getObjectConfig(objectApiName) != null;
    }

    public static Boolean isSentinel(Field_History_Config__mdt cfg) {
        return cfg != null && isSentinelField(cfg.Field_API_Name__c);
    }

    public static Boolean isSentinelField(String fieldApiName) {
        return fieldApiName != null && fieldApiName.trim() == OBJECT_SENTINEL_FIELD;
    }

    public static Boolean isSystemField(String fieldApiName) {
        return fieldApiName != null && SYSTEM_FIELDS.contains(fieldApiName.trim().toLowerCase());
    }

    private static void ensureCache() {
        if (cache == null) {
            buildCache();
        }
    }

    private static void buildCache() {
        Map<String, ObjectHistoryConfig> result = new Map<String, ObjectHistoryConfig>();
        Set<String> disabled = new Set<String>();
        List<Field_History_Config__mdt> all = getAllConfigs();

        // Pass 1: collect objects whose sentinel kill switch is off.
        for (Field_History_Config__mdt cfg : all) {
            if (String.isBlank(cfg.Object_API_Name__c) || !isSentinel(cfg)) {
                continue;
            }
            if (cfg.Object_API_Name__c.equalsIgnoreCase(ARCHIVE_JOB_OBJECT)) {
                continue;
            }
            // Explicit false only — null/true leave the object enabled.
            if (cfg.Object_Enabled__c == false) {
                disabled.add(cfg.Object_API_Name__c.toLowerCase());
            }
        }

        // Pass 2: compile active field rows for enabled objects.
        for (Field_History_Config__mdt cfg : all) {
            if (String.isBlank(cfg.Object_API_Name__c) || String.isBlank(cfg.Field_API_Name__c)) {
                continue;
            }
            if (isSentinel(cfg) || cfg.Active__c != true) {
                continue;
            }
            if (cfg.Object_API_Name__c.equalsIgnoreCase(ARCHIVE_JOB_OBJECT)) {
                continue;
            }
            String key = cfg.Object_API_Name__c.toLowerCase();
            if (disabled.contains(key)) {
                continue;
            }
            ObjectHistoryConfig ohc = result.get(key);
            if (ohc == null) {
                ohc = new ObjectHistoryConfig();
                result.put(key, ohc);
            }
            String fieldName = cfg.Field_API_Name__c.trim();
            ohc.allFields.add(fieldName);
            if (String.isNotBlank(cfg.Field_Type__c)) {
                ohc.fieldTypes.put(fieldName.toLowerCase(), cfg.Field_Type__c.trim());
            }
            if (cfg.Track_On_Create__c) {
                ohc.createFields.add(fieldName);
            }
            if (cfg.Track_On_Update__c) {
                ohc.updateFields.add(fieldName);
            }
            if (cfg.Track_On_Delete__c) {
                ohc.deleteFields.add(fieldName);
            }
            if (cfg.Track_On_Undelete__c) {
                ohc.undeleteFields.add(fieldName);
            }
        }

        cache = result;
        disabledObjects = disabled;
    }

    /** Clears the transaction cache. Primarily used by tests. */
    @TestVisible
    private static void resetCache() {
        cache = null;
        disabledObjects = null;
    }
}
