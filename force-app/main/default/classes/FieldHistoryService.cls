/**
 * 
 *
 * Drop a single call to {@link #captureChanges} into any object's after-trigger
 * and every field configured in Field_History_Config__mdt will be captured.
 * Generic, bulk-safe field history capture engine.
 * The ENTIRE trigger batch is aggregated into a SINGLE Field_History_Event__e
 * (all records + all of their tracked field changes travel as one JSON payload
 * in Changes__c). So updating 100 records publishes ONE event, not 100. The only
 * time more than one event is emitted is when the JSON payload would exceed the
 * Changes__c long-text-area capacity, in which case the batch is split across the
 * fewest events needed. The platform event trigger then asynchronously fans the
 * payload back out into Custom_Field_History__c rows in a single bulk insert, so
 * the DML transaction of the tracked object is never slowed down.
 *
 * Usage (from any trigger):
 *   FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
 */
public with sharing class FieldHistoryService {

    public static final String OP_CREATE = 'Create';
    public static final String OP_UPDATE = 'Update';
    public static final String OP_DELETE = 'Delete';
    public static final String OP_UNDELETE = 'Undelete';

    // Headroom below the 131,072 char long-text-area limit for the JSON payload.
    @TestVisible
    private static Integer maxPayloadChars = 120000;

    /** Number of events published in this transaction (tests assert this is 1 for a normal batch). */
    @TestVisible
    private static Integer publishedEventCount = 0;

    // Field metadata describe results are cached per-object for the transaction.
    private static Map<String, Map<String, Schema.SObjectField>> fieldMapCache =
        new Map<String, Map<String, Schema.SObjectField>>();

    /**
     * Entry point invoked from an object trigger. Determines the object, reads
     * its history configuration, aggregates every changed record in the batch
     * into a single platform event (or the fewest events that fit the payload
     * limit) and publishes them all in one bulk call.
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

        // Object-level kill switch (Field_History_Config__mdt sentinel with Object_Enabled__c = false).
        if (!FieldHistoryConfigProvider.isObjectEnabled(objectApiName)) {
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

        // Collect every changed record in the batch.
        List<FieldHistoryRecordChange> recordChanges = new List<FieldHistoryRecordChange>();

        for (SObject record : records) {

            List<FieldHistoryChange> changes = buildChanges(
                objectApiName, operation, record, oldMap, fields, fieldMap
            );
            
            if (!changes.isEmpty()) {
                recordChanges.add(new FieldHistoryRecordChange(record.Id, changes));
            }
        }

        if (recordChanges.isEmpty()) {
            return; // Nothing tracked changed in this batch.
        }

        publish(buildEvents(objectApiName, operationLabel, recordChanges));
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

    /**
     * Collects every tracked field change for a single record, honoring the
     * per-operation semantics (create/undelete = snapshot of new values,
     * delete = snapshot of old values, update = only genuinely changed fields).
     */
    private static List<FieldHistoryChange> buildChanges(
        String objectApiName,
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
            if (!isValidField(fieldMap, fieldName) || isLongTextField(fieldMap, fieldName)) {
                continue;
            }
            String fieldType = resolveFieldType(objectApiName, fieldName, fieldMap);
            switch on operation {
                when AFTER_INSERT, AFTER_UNDELETE {
                    String newVal = stringify(record.get(fieldName));
                    if (newVal == null) {
                        continue; // Skip empty snapshot rows.
                    }
                    changes.add(new FieldHistoryChange(fieldName, null, newVal, fieldType));
                }
                when AFTER_DELETE {
                    String oldVal = stringify(record.get(fieldName));
                    changes.add(new FieldHistoryChange(fieldName, oldVal, null, fieldType));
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
                    changes.add(new FieldHistoryChange(
                        fieldName, stringify(oldRaw), stringify(newRaw), fieldType
                    ));
                }
                when else {
                    continue;
                }
            }
        }
        return changes;
    }

    private static Boolean isValidField(Map<String, Schema.SObjectField> fieldMap, String fieldName) {
        return fieldMap.containsKey(fieldName.toLowerCase());
    }

    private static Boolean isLongTextField(Map<String, Schema.SObjectField> fieldMap, String fieldName) {
        Schema.SObjectField field = fieldMap.get(fieldName.toLowerCase());
        return field != null && field.getDescribe().getType() == Schema.DisplayType.TEXTAREA;
    }

    /**
     * Prefers the type stored on Field_History_Config__mdt. Describes the field
     * only when an older config row has no type yet.
     */
    private static String resolveFieldType(
        String objectApiName,
        String fieldName,
        Map<String, Schema.SObjectField> fieldMap
    ) {
        String configured = FieldHistoryConfigProvider.getFieldType(objectApiName, fieldName);
        if (String.isNotBlank(configured)) {
            return configured;
        }
        Schema.SObjectField field = fieldMap.get(fieldName.toLowerCase());
        return field == null ? null : String.valueOf(field.getDescribe().getType());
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
    /**
     * Packs the batch's record changes into the fewest events possible, keeping
     * each event's JSON payload within the long-text-area limit. In the common
     * case this returns exactly one event for the whole transaction.
     */
    private static List<Field_History_Event__e> buildEvents(
        String objectApiName,
        String operationLabel,
        List<FieldHistoryRecordChange> recordChanges
    ) {
        List<Field_History_Event__e> events = new List<Field_History_Event__e>();
        List<FieldHistoryRecordChange> buffer = new List<FieldHistoryRecordChange>();
        Integer bufferLen = 2; // Accounts for the enclosing [ ] of the JSON array.

        for (FieldHistoryRecordChange rc : recordChanges) {
            Integer entryLen = JSON.serialize(rc).length() + 1; // + comma separator
            if (!buffer.isEmpty() && (bufferLen + entryLen) > maxPayloadChars) {
                events.add(newEvent(objectApiName, operationLabel, buffer));
                buffer = new List<FieldHistoryRecordChange>();
                bufferLen = 2;
            }
            buffer.add(rc);
            bufferLen += entryLen;
        }
        if (!buffer.isEmpty()) {
            events.add(newEvent(objectApiName, operationLabel, buffer));
        }
        return events;
    }

    private static Field_History_Event__e newEvent(
        String objectApiName,
        String operation,
        List<FieldHistoryRecordChange> recordChanges
    ) {
        return new Field_History_Event__e(
            Object_Name__c = objectApiName,
            Operation__c = operation,
            Changes__c = JSON.serialize(recordChanges),
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = Request.getCurrent().getRequestId()
        );
    }

    /**
     * Publishes the collected events in a single bulk call. Any event that fails
     * to publish is captured as a Field_History_Log__c row (including its payload
     * so it can be inspected or replayed) in addition to being logged, so the
     * failure is never lost in a transient debug log. A failed publish must never
     * roll back the caller's DML.
     */
    private static void publish(List<Field_History_Event__e> events) {
        if (events == null || events.isEmpty()) {
            return;
        }
        publishedEventCount += events.size();
        List<Database.SaveResult> results = EventBus.publish(events);

        List<Field_History_Log__c> failureLogs = new List<Field_History_Log__c>();
        for (Integer i = 0; i < results.size(); i++) {
            Database.SaveResult sr = results[i];
            if (sr.isSuccess()) {
                continue;
            }
            Field_History_Event__e failedEvent = events[i];
            List<String> messages = new List<String>();
            String statusCode = null;
            for (Database.Error err : sr.getErrors()) {
                if (statusCode == null) {
                    statusCode = String.valueOf(err.getStatusCode());
                }
                messages.add(err.getStatusCode() + ' - ' + err.getMessage());
                System.debug(LoggingLevel.ERROR,
                    'FieldHistoryService failed to publish Field_History_Event__e: ' +
                    err.getStatusCode() + ' - ' + err.getMessage());
            }
            failureLogs.add(new Field_History_Log__c(
                Message__c = String.join(messages, '\n'),
                Status_Code__c = statusCode,
                Object_Name__c = failedEvent.Object_Name__c,
                Operation__c = failedEvent.Operation__c,
                Transaction_Id__c = failedEvent.Transaction_Id__c,
                Changes__c = failedEvent.Changes__c,
                Logged_By__c = UserInfo.getUserId(),
                Log_Timestamp__c = System.now()
            ));
        }

        if (!failureLogs.isEmpty()) {
            // Best-effort persistence: a logging failure must never bubble up and
            // roll back the caller's DML, so use allOrNone = false.
            Database.insert(failureLogs, false);
        }
    }

}
