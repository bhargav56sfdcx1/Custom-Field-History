/**
 * Audit rows are written by the platform event subscriber and removed only
 * by the archive batch after a successful copy. Users cannot change or delete them.
 */
trigger CustomFieldHistoryLockTrigger on Custom_Field_History__c (before update, before delete) {
    if (Trigger.isDelete && System.isBatch()) {
        return;
    }
    List<Custom_Field_History__c> rows = Trigger.isDelete ? Trigger.old : Trigger.new;
    for (Custom_Field_History__c row : rows) {
        row.addError('Audit trail records cannot be edited or deleted.');
    }
}
