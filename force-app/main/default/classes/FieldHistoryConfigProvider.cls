/**
 * Central, cached accessor for the Field_History_Config__mdt custom metadata.
 *
 * The metadata drives *what* the framework tracks: for every object it exposes
 * the set of fields that should be captured per DML operation (create, update,
 * delete, undelete). Results are cached for the life of the transaction so the
 * generic trigger service never issues repeated metadata queries.
 */
public with sharing class FieldHistoryConfigProvider {
    /** Allows tests to inject configuration without depending on deployed CMDT records. */
    @TestVisible
    private static List<Field_History_Config__mdt> configOverride;

    private static Map<String, ObjectHistoryConfig> cache;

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
    }

    /**
     * Returns every active configuration record. In test context the injected
     * override (if any) is returned so the suite is deterministic.
     */
    public static List<Field_History_Config__mdt> getActiveConfigs() {
        if (configOverride != null) {
            return configOverride;
        }
        return [
            SELECT DeveloperName, Object_API_Name__c, Field_API_Name__c,
                   Track_On_Create__c, Track_On_Update__c,
                   Track_On_Delete__c, Track_On_Undelete__c, Active__c
            FROM Field_History_Config__mdt
            WHERE Active__c = true
        ];
    }

    /**
     * Returns the compiled tracking configuration for a single object, or null
     * when the object is not configured for history tracking.
     */
    public static ObjectHistoryConfig getObjectConfig(String objectApiName) {
        if (String.isBlank(objectApiName)) {
            return null;
        }
        if (cache == null) {
            cache = buildCache();
        }
        return cache.get(objectApiName.toLowerCase());
    }

    public static Boolean isObjectTracked(String objectApiName) {
        return getObjectConfig(objectApiName) != null;
    }

    private static Map<String, ObjectHistoryConfig> buildCache() {
        Map<String, ObjectHistoryConfig> result = new Map<String, ObjectHistoryConfig>();
        for (Field_History_Config__mdt cfg : getActiveConfigs()) {
            if (String.isBlank(cfg.Object_API_Name__c) || String.isBlank(cfg.Field_API_Name__c)) {
                continue;
            }
            String key = cfg.Object_API_Name__c.toLowerCase();
            ObjectHistoryConfig ohc = result.get(key);
            if (ohc == null) {
                ohc = new ObjectHistoryConfig();
                result.put(key, ohc);
            }
            String fieldName = cfg.Field_API_Name__c.trim();
            ohc.allFields.add(fieldName);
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
        return result;
    }

    /** Clears the transaction cache. Primarily used by tests. */
    @TestVisible
    private static void resetCache() {
        cache = null;
    }
}
