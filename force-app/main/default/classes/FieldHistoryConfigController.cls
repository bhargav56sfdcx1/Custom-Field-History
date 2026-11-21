/**
 * Apex controller for the fieldHistoryConfig LWC.
 *
 * Exposes read helpers (trackable objects, object fields, existing config) and a
 * save method that persists Field_History_Config__mdt records through the
 * Metadata API. Custom metadata cannot be modified with standard DML, so writes
 * are done with Metadata.Operations.enqueueDeployment.
 */
public with sharing class FieldHistoryConfigController {
    /** Object suffixes that should never be offered for tracking. */
    private static final Set<String> EXCLUDED_SUFFIXES = new Set<String>{
        '__mdt', '__e', '__x', '__history', '__share', '__feed', '__tag',
        '__changeevent', '__b'
    };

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
        @AuraEnabled public Boolean trackOnCreate;
        @AuraEnabled public Boolean trackOnUpdate;
        @AuraEnabled public Boolean trackOnDelete;
        @AuraEnabled public Boolean trackOnUndelete;
        @AuraEnabled public Boolean active;
    }

    // ---------------------------------------------------------------------
    // Reads
    // ---------------------------------------------------------------------

    /** Returns every trackable object (label + API name), sorted by label. */
    @AuraEnabled(cacheable=true)
    public static List<SelectOption> getTrackableObjects() {
        List<SelectOption> options = new List<SelectOption>();
        try {
            for (Schema.SObjectType sot : Schema.getGlobalDescribe().values()) {
                Schema.DescribeSObjectResult dsr = sot.getDescribe();
                if (!isTrackableObject(dsr)) {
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

    /** Returns all existing history configuration records (active and inactive). */
    @AuraEnabled(cacheable=true)
    public static List<ConfigWrapper> getExistingConfigs() {
        List<ConfigWrapper> wrappers = new List<ConfigWrapper>();
        for (Field_History_Config__mdt cfg : [
            SELECT DeveloperName, MasterLabel, Object_API_Name__c, Field_API_Name__c,
                   Track_On_Create__c, Track_On_Update__c, Track_On_Delete__c,
                   Track_On_Undelete__c, Active__c
            FROM Field_History_Config__mdt
            ORDER BY Object_API_Name__c, Field_API_Name__c
        ]) {
            ConfigWrapper w = new ConfigWrapper();
            w.developerName = cfg.DeveloperName;
            w.masterLabel = cfg.MasterLabel;
            w.objectApiName = cfg.Object_API_Name__c;
            w.fieldApiName = cfg.Field_API_Name__c;
            w.trackOnCreate = cfg.Track_On_Create__c;
            w.trackOnUpdate = cfg.Track_On_Update__c;
            w.trackOnDelete = cfg.Track_On_Delete__c;
            w.trackOnUndelete = cfg.Track_On_Undelete__c;
            w.active = cfg.Active__c;
            wrappers.add(w);
        }
        return wrappers;
    }

    // ---------------------------------------------------------------------
    // Write (Metadata API)
    // ---------------------------------------------------------------------

    /**
     * Creates/updates Field_History_Config__mdt records for the supplied
     * configuration and returns the async deployment job id.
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

    private static Metadata.CustomMetadata toMetadataRecord(ConfigWrapper w) {
        if (String.isBlank(w.objectApiName) || String.isBlank(w.fieldApiName)) {
            throw new FieldHistoryException('Object API Name and Field API Name are required.');
        }
        String devName = String.isNotBlank(w.developerName)
            ? w.developerName
            : buildDeveloperName(w.objectApiName, w.fieldApiName);
        String label = String.isNotBlank(w.masterLabel)
            ? w.masterLabel
            : (w.objectApiName + ' ' + w.fieldApiName);
        if (label.length() > 40) {
            label = label.substring(0, 40);
        }

        Metadata.CustomMetadata cm = new Metadata.CustomMetadata();
        cm.fullName = 'Field_History_Config.' + devName;
        cm.label = label;
        cm.values = new List<Metadata.CustomMetadataValue>();
        cm.values.add(field('Object_API_Name__c', w.objectApiName));
        cm.values.add(field('Field_API_Name__c', w.fieldApiName));
        cm.values.add(field('Track_On_Create__c', boolOrTrue(w.trackOnCreate)));
        cm.values.add(field('Track_On_Update__c', boolOrTrue(w.trackOnUpdate)));
        cm.values.add(field('Track_On_Delete__c', boolOrTrue(w.trackOnDelete)));
        cm.values.add(field('Track_On_Undelete__c', boolOrTrue(w.trackOnUndelete)));
        cm.values.add(field('Active__c', boolOrTrue(w.active)));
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

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------
    private static Boolean isTrackableObject(Schema.DescribeSObjectResult dsr) {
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
        return true;
    }

    private static AuraHandledException newAuraException(Exception e) {
        AuraHandledException ex = new AuraHandledException(e.getMessage());
        ex.setMessage(e.getMessage());
        return ex;
    }

    private class SelectOptionComparator implements Comparator<SelectOption> {
        public Integer compare(SelectOption a, SelectOption b) {
            return a.label.compareToIgnoreCase(b.label);
        }
    }

    private class FieldOptionComparator implements Comparator<FieldOption> {
        public Integer compare(FieldOption a, FieldOption b) {
            return a.label.compareToIgnoreCase(b.label);
        }
    }
}
