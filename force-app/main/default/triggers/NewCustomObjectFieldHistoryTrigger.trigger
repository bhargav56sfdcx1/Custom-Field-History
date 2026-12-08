/**
 * Forwards New Custom Object after-save events to the Custom Field History framework.
 * Which fields are captured is decided by Field_History_Config__mdt.
 */
trigger NewCustomObjectFieldHistoryTrigger on New_Custom_Object__c (after insert, after update, after delete, after undelete) {
    FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
}
