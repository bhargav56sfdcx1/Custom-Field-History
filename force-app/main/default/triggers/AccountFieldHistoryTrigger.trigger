/**
 * SAMPLE trigger showing how to plug any object into the Custom Field History
 * framework.
 *
 * To track another object, create a trigger just like this one (on the four
 * after-events) and forward the trigger context to FieldHistoryService. The
 * service decides what to capture based purely on Field_History_Config__mdt, so
 * no per-object Apex is required beyond this one-line handoff.
 */
trigger AccountFieldHistoryTrigger on Account (after insert, after update, after delete, after undelete) {
    FieldHistoryService.captureChanges(Trigger.operationType, Trigger.new, Trigger.oldMap);
}
