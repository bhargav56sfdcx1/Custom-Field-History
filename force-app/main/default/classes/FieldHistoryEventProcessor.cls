/**
 * Transforms published Field_History_Event__e platform events into persistent
 * Custom_Field_History__c rows.
 *
 * Each event represents an entire trigger batch: its Changes__c payload is a JSON
 * list of records, each with its own list of field changes. This processor fans
 * every event back out into one Custom_Field_History__c row per field change and
 * inserts the entire batch - across ALL events and ALL records - in a single DML
 * statement with partial-success handling, so it stays bulk-safe no matter how
 * many events, records or fields are involved.
 *
 * A repeated EventUuid is skipped. The first delivery stores that id on
 * Field_History_Event_Receipt__c. A later bus duplicate has the same EventUuid
 * and a new ReplayId, and this check drops it before another insert.
 */
public with sharing class FieldHistoryEventProcessor {

    //This method process the events and insert the audit records into the Custom_Field_History__c object.
    public static void process(List<Field_History_Event__e> events) {
        if (events == null || events.isEmpty()) {
            return;
        }

        Set<String> seenEventUuids = loadSeenEventUuids(events);
        List<Custom_Field_History__c> Auditrecords = new List<Custom_Field_History__c>();
        List<String> rowEventUuids = new List<String>();
        List<Field_History_Log__c> failureLogs = new List<Field_History_Log__c>();

        for (Field_History_Event__e evt : events) {
            String eventUuid = evt.EventUuid;
            // add() is false when this EventUuid was already handled in this batch
            // or stored on a receipt by an earlier delivery.
            if (String.isNotBlank(eventUuid) && !seenEventUuids.add(eventUuid)) {
                continue;
            }

            Id changedBy = toUserId(evt.Changed_By__c);

            List<FieldHistoryRecordChange> recordChanges;
            try {
                recordChanges = parseChanges(evt.Changes__c);
            } catch (Exception e) {
                // A malformed payload would otherwise be silently dropped.
                System.debug(LoggingLevel.ERROR,
                    'FieldHistoryEventProcessor could not parse Changes__c payload: ' + e.getMessage());
                failureLogs.add(buildFailureLog(
                    'Could not parse Changes__c payload: ' + e.getMessage(),
                    'PARSE_ERROR',
                    evt.Object_Name__c,
                    evt.Operation__c,
                    evt.Transaction_Id__c,
                    evt.Changes__c,
                    changedBy
                ));
                continue;
            }

            for (FieldHistoryRecordChange rc : recordChanges) {
                if (rc == null || rc.c == null) {
                    continue;
                }
                for (FieldHistoryChange change : rc.c) {
                    Custom_Field_History__c row = new Custom_Field_History__c(
                        Object_Name__c = evt.Object_Name__c,
                        Record_Id__c = rc.r,
                        Field_Name__c = change.f,
                        Operation__c = evt.Operation__c,
                        Changed_By__c = changedBy,
                        Change_Timestamp__c = evt.Change_Timestamp__c,
                        Transaction_Id__c = evt.Transaction_Id__c,
                        Event_Uuid__c = eventUuid
                    );
                    FieldHistoryValueMapper.apply(row, change.t, change.o, change.n);
                    Auditrecords.add(row);
                    rowEventUuids.add(eventUuid);
                }
            }
        }

        List<Field_History_Event_Receipt__c> receipts = new List<Field_History_Event_Receipt__c>();
        if (!Auditrecords.isEmpty()) {
           
            List<Database.SaveResult> results = Database.insert(Auditrecords, false);
            
            Set<String> storedEventUuids = new Set<String>();
            for (Integer i = 0; i < results.size(); i++) {
                Database.SaveResult sr = results[i];
                if (sr.isSuccess()) {
                    if (String.isNotBlank(rowEventUuids[i])) {
                        storedEventUuids.add(rowEventUuids[i]);
                    }
                    continue;
                }
                Custom_Field_History__c failed = Auditrecords[i];
                List<String> messages = new List<String>();
                String statusCode = null;
                for (Database.Error err : sr.getErrors()) {
                    if (statusCode == null) {
                        statusCode = String.valueOf(err.getStatusCode());
                    }
                    messages.add(err.getStatusCode() + ' - ' + err.getMessage());
                    System.debug(LoggingLevel.ERROR,
                        'FieldHistoryEventProcessor failed to insert Custom_Field_History__c: ' +
                        err.getStatusCode() + ' - ' + err.getMessage());
                }
                // Preserve the failed row so it can be inspected or replayed.
                String failedRowJson = JSON.serialize(new Map<String, Object>{
                    'r' => failed.Record_Id__c,
                    'f' => failed.Field_Name__c,
                    't' => failed.Field_Type__c,
                    'o' => FieldHistoryValueMapper.displayOld(failed),
                    'n' => FieldHistoryValueMapper.displayNew(failed)
                });
                failureLogs.add(buildFailureLog(
                    'Failed to insert Custom_Field_History__c for ' +
                        failed.Object_Name__c + '.' + failed.Field_Name__c +
                        ' (record ' + failed.Record_Id__c + '): ' + String.join(messages, '\n'),
                    statusCode,
                    failed.Object_Name__c,
                    failed.Operation__c,
                    failed.Transaction_Id__c,
                    failedRowJson,
                    failed.Changed_By__c
                ));
            }
            for (String storedEventUuid : storedEventUuids) {
                receipts.add(new Field_History_Event_Receipt__c(Event_Uuid__c = storedEventUuid));
            }
        }

        persistReceipts(receipts);
        persistFailureLogs(failureLogs);
    }

    /**
     * EventUuids already stored from an earlier delivery. Blank ids are ignored:
     * a message with no EventUuid cannot be recognized on the next delivery.
     */
    private static Set<String> loadSeenEventUuids(List<Field_History_Event__e> events) {
        Set<String> incoming = new Set<String>();
        for (Field_History_Event__e evt : events) {
            if (String.isNotBlank(evt.EventUuid)) {
                incoming.add(evt.EventUuid);
            }
        }
        Set<String> seen = new Set<String>();
        if (incoming.isEmpty()) {
            return seen;
        }
        for (Field_History_Event_Receipt__c receipt : [
            SELECT Event_Uuid__c
            FROM Field_History_Event_Receipt__c
            WHERE Event_Uuid__c IN :incoming
        ]) {
            seen.add(receipt.Event_Uuid__c);
        }
        return seen;
    }

    /**
     * Records each EventUuid this batch handled. A failure here must not escape
     * the trigger: the history rows from this delivery stay, and a later
     * duplicate would be inserted again only if the receipt itself is missing.
     */
    private static void persistReceipts(List<Field_History_Event_Receipt__c> receipts) {
        if (receipts == null || receipts.isEmpty()) {
            return;
        }
        try {
            Database.insert(receipts, false);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR,
                'FieldHistoryEventProcessor could not persist Field_History_Event_Receipt__c: ' + e.getMessage());
        }
    }

    /**
     * Best-effort persistence of subscriber failures. A logging failure must
     * never bubble up and roll back (or trigger a retry of) the event batch, so
     * we swallow any exception here after a debug log.
     */
    private static void persistFailureLogs(List<Field_History_Log__c> failureLogs) {
        if (failureLogs == null || failureLogs.isEmpty()) {
            return;
        }
        try {
            Database.insert(failureLogs, false);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR,
                'FieldHistoryEventProcessor could not persist Field_History_Log__c: ' + e.getMessage());
        }
    }

    private static Field_History_Log__c buildFailureLog(
        String message,
        String statusCode,
        String objectName,
        String operation,
        String transactionId,
        String changesJson,
        Id loggedBy
    ) {
        return new Field_History_Log__c(
            Message__c = message,
            Status_Code__c = statusCode,
            Object_Name__c = objectName,
            Operation__c = operation,
            Transaction_Id__c = transactionId,
            Changes__c = changesJson,
            Logged_By__c = loggedBy,
            Log_Timestamp__c = System.now()
        );
    }

    private static List<FieldHistoryRecordChange> parseChanges(String payload) {
        if (String.isBlank(payload)) {
            return new List<FieldHistoryRecordChange>();
        }
        List<FieldHistoryRecordChange> changes =
            (List<FieldHistoryRecordChange>) JSON.deserialize(payload, List<FieldHistoryRecordChange>.class);
        return changes == null ? new List<FieldHistoryRecordChange>() : changes;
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
