/**
 * Forwards Contact after-save events to the Custom Field History framework.
 * Which fields are captured is decided by Field_History_Config__mdt.
 */
trigger ContactFieldHistoryTrigger on Contact (after insert, after update, after delete, after undelete) {
    FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
}
