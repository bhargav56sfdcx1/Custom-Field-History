@IsTest
private class CustomFieldHistoryLockTriggerTest {

    @IsTest
    static void usersCannotUpdateOrDeleteHistory() {
        Custom_Field_History__c row = historyRow();
        insert row;

        row.New_Text_Value__c = 'Changed by a user';
        DmlException updateError;
        try {
            update row;
        } catch (DmlException e) {
            updateError = e;
        }
        System.assertNotEquals(null, updateError, 'An update must be rejected');
        System.assert(updateError.getMessage().contains('cannot be edited or deleted'));

        DmlException deleteError;
        try {
            delete row;
        } catch (DmlException e) {
            deleteError = e;
        }
        System.assertNotEquals(null, deleteError, 'A delete must be rejected');
        System.assert(deleteError.getMessage().contains('cannot be edited or deleted'));
        System.assertEquals(1, [SELECT COUNT() FROM Custom_Field_History__c WHERE Id = :row.Id]);
    }

    private static Custom_Field_History__c historyRow() {
        return new Custom_Field_History__c(
            Object_Name__c = 'Account',
            Record_Id__c = '001000000000001AAA',
            Field_Name__c = 'Name',
            Operation__c = 'Update',
            Old_Text_Value__c = 'Before',
            New_Text_Value__c = 'After'
        );
    }
}
