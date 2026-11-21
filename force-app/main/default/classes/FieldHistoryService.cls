/**
 * Generic, bulk-safe field history capture engine.
 *
 * Drop a single call to {@link #captureChanges} into any object's after-trigger
 * and every field configured in Field_History_Config__mdt will be captured.
 *
 * For each affected record, ALL of its tracked field changes are aggregated into
 * a single Field_History_Event__e (the field-level detail is carried as a JSON
 * payload in Changes__c). This keeps the number of published events proportional
 * to the number of records - not the number of changed fields - which is far
 * kinder to the org's event publishing allocation. The platform event trigger
 * then asynchronously fans each event back out into Custom_Field_History__c
 * rows, so the DML transaction of the tracked object is never slowed down.
 *
 * Usage (from any trigger):
 *   FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
 */
public with sharing class FieldHistoryService {
    public static final String OP_CREATE = 'Create';
    public static final String OP_UPDATE = 'Update';
    public static final String OP_DELETE = 'Delete';
    public static final String OP_UNDELETE = 'Undelete';

    // Field metadata describe results are cached per-object for the transaction.
    private static Map<String, Map<String, Schema.SObjectField>> fieldMapCache =
        new Map<String, Map<String, Schema.SObjectField>>();

    /**
     * Entry point invoked from an object trigger. Determines the object, reads
     * its history configuration, builds ONE platform event per changed record
     * and publishes them all in a single bulk call.
     */
    public static void captureChanges(
        TriggerOperation operation,
        List<SObject> newRecords,
        Map<Id, SObject> oldMap
    ) {
        String objectApiName = resolveObjectName(newRecords, oldMap);
        if (objectApiName == null) {
            return;
        }

        FieldHistoryConfigProvider.ObjectHistoryConfig cfg =
            FieldHistoryConfigProvider.getObjectConfig(objectApiName);
        if (cfg == null) {
            return; // Object is not configured for history tracking.
        }

        String operationLabel;
        Set<String> fields;
        // For delete the "records" come from Trigger.old; otherwise Trigger.new.
        List<SObject> records;

        switch on operation {
            when AFTER_INSERT {
                operationLabel = OP_CREATE;
                fields = cfg.createFields;
                records = newRecords;
            }
            when AFTER_UPDATE {
                operationLabel = OP_UPDATE;
                fields = cfg.updateFields;
                records = newRecords;
            }
            when AFTER_DELETE {
                operationLabel = OP_DELETE;
                fields = cfg.deleteFields;
                records = oldMap == null ? null : oldMap.values();
            }
            when AFTER_UNDELETE {
                operationLabel = OP_UNDELETE;
                fields = cfg.undeleteFields;
                records = newRecords;
            }
            when else {
                return; // Tracking only runs in after-events.
            }
        }

        if (fields == null || fields.isEmpty() || records == null || records.isEmpty()) {
            return;
        }

        Map<String, Schema.SObjectField> fieldMap = getFieldMap(objectApiName);
        List<Field_History_Event__e> events = new List<Field_History_Event__e>();

        for (SObject record : records) {
            List<FieldHistoryChange> changes = buildChanges(
                operation, record, oldMap, fields, fieldMap
            );
            if (changes.isEmpty()) {
                continue; // Nothing tracked changed on this record.
            }
            events.add(newEvent(objectApiName, record.Id, operationLabel, changes));
        }

        publish(events);
    }

    /**
     * Collects every tracked field change for a single record, honoring the
     * per-operation semantics (create/undelete = snapshot of new values,
     * delete = snapshot of old values, update = only genuinely changed fields).
     */
    private static List<FieldHistoryChange> buildChanges(
        TriggerOperation operation,
        SObject record,
        Map<Id, SObject> oldMap,
        Set<String> fields,
        Map<String, Schema.SObjectField> fieldMap
    ) {
        List<FieldHistoryChange> changes = new List<FieldHistoryChange>();
        SObject oldRecord = (operation == TriggerOperation.AFTER_UPDATE && oldMap != null)
            ? oldMap.get(record.Id)
            : null;

        for (String fieldName : fields) {
            if (!isValidField(fieldMap, fieldName)) {
                continue;
            }
            switch on operation {
                when AFTER_INSERT, AFTER_UNDELETE {
                    String newVal = stringify(record.get(fieldName));
                    if (newVal == null) {
                        continue; // Skip empty snapshot rows.
                    }
                    changes.add(new FieldHistoryChange(fieldName, null, newVal));
                }
                when AFTER_DELETE {
                    String oldVal = stringify(record.get(fieldName));
                    changes.add(new FieldHistoryChange(fieldName, oldVal, null));
                }
                when AFTER_UPDATE {
                    if (oldRecord == null) {
                        continue;
                    }
                    Object oldRaw = oldRecord.get(fieldName);
                    Object newRaw = record.get(fieldName);
                    if (valuesEqual(oldRaw, newRaw)) {
                        continue; // Only capture genuine changes.
                    }
                    changes.add(new FieldHistoryChange(fieldName, stringify(oldRaw), stringify(newRaw)));
                }
                when else {
                    continue;
                }
            }
        }
        return changes;
    }

    private static Field_History_Event__e newEvent(
        String objectApiName,
        Id recordId,
        String operation,
        List<FieldHistoryChange> changes
    ) {
        return new Field_History_Event__e(
            Object_Name__c = objectApiName,
            Record_Id__c = recordId,
            Operation__c = operation,
            Changes__c = JSON.serialize(changes),
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = Request.getCurrent().getRequestId()
        );
    }

    /**
     * Publishes the collected events in a single bulk call and surfaces any
     * publish failures via debug logs (a failed publish must never roll back the
     * caller's DML).
     */
    private static void publish(List<Field_History_Event__e> events) {
        if (events == null || events.isEmpty()) {
            return;
        }
        List<Database.SaveResult> results = EventBus.publish(events);
        for (Database.SaveResult sr : results) {
            if (!sr.isSuccess()) {
                for (Database.Error err : sr.getErrors()) {
                    System.debug(LoggingLevel.ERROR,
                        'FieldHistoryService failed to publish Field_History_Event__e: ' +
                        err.getStatusCode() + ' - ' + err.getMessage());
                }
            }
        }
    }

    private static String resolveObjectName(List<SObject> newRecords, Map<Id, SObject> oldMap) {
        if (newRecords != null && !newRecords.isEmpty()) {
            return newRecords[0].getSObjectType().getDescribe().getName();
        }
        if (oldMap != null && !oldMap.isEmpty()) {
            return oldMap.values()[0].getSObjectType().getDescribe().getName();
        }
        return null;
    }

    private static Map<String, Schema.SObjectField> getFieldMap(String objectApiName) {
        String key = objectApiName.toLowerCase();
        if (!fieldMapCache.containsKey(key)) {
            Schema.SObjectType sot = Schema.getGlobalDescribe().get(objectApiName);
            fieldMapCache.put(key,
                sot == null ? new Map<String, Schema.SObjectField>() : sot.getDescribe().fields.getMap());
        }
        return fieldMapCache.get(key);
    }

    private static Boolean isValidField(Map<String, Schema.SObjectField> fieldMap, String fieldName) {
        return fieldMap.containsKey(fieldName.toLowerCase());
    }

    /**
     * Case-sensitive value comparison. Apex's `==` on String is case
     * insensitive, so we compare the string representations with equals() to
     * ensure a change from "abc" to "ABC" is still captured as an edit.
     */
    private static Boolean valuesEqual(Object a, Object b) {
        String sa = stringify(a);
        String sb = stringify(b);
        if (sa == null && sb == null) {
            return true;
        }
        if (sa == null || sb == null) {
            return false;
        }
        return sa.equals(sb);
    }

    private static String stringify(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Blob) {
            return '[Blob ' + ((Blob) value).size() + ' bytes]';
        }
        return String.valueOf(value);
    }
}
