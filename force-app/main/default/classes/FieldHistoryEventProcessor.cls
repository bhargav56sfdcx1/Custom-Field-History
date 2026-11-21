/**
 * Transforms published Field_History_Event__e platform events into persistent
 * Custom_Field_History__c rows.
 *
 * Each event represents one record and carries all of that record's tracked
 * field changes as a JSON payload (Changes__c). This processor fans every event
 * back out into one Custom_Field_History__c row per field change and inserts the
 * entire batch - across ALL events - in a single DML statement with
 * partial-success handling, so it stays bulk-safe no matter how many events or
 * fields are involved.
 */
public with sharing class FieldHistoryEventProcessor {
    public static void process(List<Field_History_Event__e> events) {
        if (events == null || events.isEmpty()) {
            return;
        }

        List<Custom_Field_History__c> logs = new List<Custom_Field_History__c>();
        for (Field_History_Event__e evt : events) {
            for (FieldHistoryChange change : parseChanges(evt.Changes__c)) {
                logs.add(new Custom_Field_History__c(
                    Object_Name__c = evt.Object_Name__c,
                    Record_Id__c = evt.Record_Id__c,
                    Field_Name__c = change.f,
                    Old_Value__c = change.o,
                    New_Value__c = change.n,
                    Operation__c = evt.Operation__c,
                    Changed_By__c = toUserId(evt.Changed_By__c),
                    Change_Timestamp__c = evt.Change_Timestamp__c,
                    Transaction_Id__c = evt.Transaction_Id__c
                ));
            }
        }

        if (logs.isEmpty()) {
            return;
        }

        List<Database.SaveResult> results = Database.insert(logs, false);
        for (Database.SaveResult sr : results) {
            if (!sr.isSuccess()) {
                for (Database.Error err : sr.getErrors()) {
                    System.debug(LoggingLevel.ERROR,
                        'FieldHistoryEventProcessor failed to insert Custom_Field_History__c: ' +
                        err.getStatusCode() + ' - ' + err.getMessage());
                }
            }
        }
    }

    private static List<FieldHistoryChange> parseChanges(String payload) {
        if (String.isBlank(payload)) {
            return new List<FieldHistoryChange>();
        }
        try {
            List<FieldHistoryChange> changes =
                (List<FieldHistoryChange>) JSON.deserialize(payload, List<FieldHistoryChange>.class);
            return changes == null ? new List<FieldHistoryChange>() : changes;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR,
                'FieldHistoryEventProcessor could not parse Changes__c payload: ' + e.getMessage());
            return new List<FieldHistoryChange>();
        }
    }

    private static Id toUserId(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            Id result = (Id) value;
            return result.getSObjectType() == User.SObjectType ? result : null;
        } catch (Exception e) {
            return null;
        }
    }
}
