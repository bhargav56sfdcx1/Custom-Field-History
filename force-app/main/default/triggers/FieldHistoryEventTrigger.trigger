/**
 * Subscribes to Field_History_Event__e and persists the changes as
 * Custom_Field_History__c rows. Kept as a thin trigger - all logic lives in
 * FieldHistoryEventProcessor.
 */
trigger FieldHistoryEventTrigger on Field_History_Event__e (after insert) {
    FieldHistoryEventProcessor.process(Trigger.new);
}
