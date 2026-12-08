@IsTest
private class FieldHistoryArchiveRunnerTest {

    @IsTest
    static void runQueuesTheArchiveBatch() {
        Id jobId = FieldHistoryArchiveRunner.run();
        System.assertNotEquals(null, jobId, 'On-demand run returns the batch job id');
    }

    @IsTest
    static void runWithZeroDaysArchivesRowsCreatedToday() {
        Custom_Field_History__c row = new Custom_Field_History__c(
            Object_Name__c = 'Account',
            Record_Id__c = '001000000000001AAA',
            Field_Name__c = 'Name',
            Field_Type__c = 'STRING',
            Old_Text_Value__c = 'Old',
            New_Text_Value__c = 'New',
            Operation__c = 'Update',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = 'TXN-TODAY'
        );
        insert row;
        // SOQL datetime filters are second-precision, so a row created in this
        // same second can miss CreatedDate < :cutoff. One minute ago is still today.
        Test.setCreatedDate(row.Id, Datetime.now().addMinutes(-1));
        FieldHistoryArchiveBatch.forceJobEnabled = true;
        FieldHistoryArchiveBatch.forceArchiveObjects = new Set<String>{ 'Account' };

        Test.startTest();
        Id jobId = FieldHistoryArchiveRunner.run(0);
        Test.stopTest();

        System.assertNotEquals(null, jobId);
        System.assertEquals(
            0,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'run(0) archives history created today'
        );
    }
}
