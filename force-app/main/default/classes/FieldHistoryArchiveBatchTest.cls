@IsTest
private class FieldHistoryArchiveBatchTest {

    @TestSetup
    static void setup() {
        List<Custom_Field_History__c> rows = new List<Custom_Field_History__c>();
        for (Integer i = 0; i < 5; i++) {
            rows.add(new Custom_Field_History__c(
                Object_Name__c = 'Account',
                Record_Id__c = '001000000000001AAA',
                Field_Name__c = 'Name',
                Field_Type__c = 'STRING',
                Old_Text_Value__c = 'Old ' + i,
                New_Text_Value__c = 'New ' + i,
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now().addMinutes(-i),
                Transaction_Id__c = 'TXN-' + i
            ));
        }
        insert rows;
    }

    @IsTest
    static void archivesAndHardDeletesSource() {
        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'All source rows should be archived and removed to reclaim storage'
        );
    }

    @IsTest
    static void mappingPreservesStructureAndCreatedDate() {
        Custom_Field_History__c r = [
            SELECT Id, Object_Name__c, Record_Id__c, Field_Name__c, Field_Type__c,
                   Old_Text_Value__c, New_Text_Value__c, Old_Long_Text_Value__c, New_Long_Text_Value__c,
                   Old_Number_Value__c, New_Number_Value__c, Old_Currency_Value__c, New_Currency_Value__c,
                   Old_Picklist_Value__c, New_Picklist_Value__c, Old_Date_Value__c, New_Date_Value__c,
                   Old_DateTime_Value__c, New_DateTime_Value__c, Old_Boolean_Value__c, New_Boolean_Value__c,
                   Old_Reference_Value__c, New_Reference_Value__c, Operation__c, Changed_By__c,
                   Change_Timestamp__c, Transaction_Id__c, CreatedDate
            FROM Custom_Field_History__c
            LIMIT 1
        ];

        Custom_Field_History_Archive__b a = FieldHistoryArchiveBatch.toArchive(r);

        System.assertEquals(r.Object_Name__c, a.Object_Name__c, 'Object name copied');
        System.assertEquals(r.Record_Id__c, a.Record_Id__c, 'Record id copied');
        System.assertEquals(r.Field_Name__c, a.Field_Name__c, 'Field name copied');
        System.assertEquals(r.Change_Timestamp__c, a.Change_Timestamp__c, 'Timestamp copied');
        System.assertEquals(r.Old_Text_Value__c, a.Old_Text_Value__c, 'Old text copied');
        System.assertEquals(r.New_Text_Value__c, a.New_Text_Value__c, 'New text copied');
        System.assertEquals(r.Field_Type__c, a.Field_Type__c, 'Field type copied');
        System.assertEquals(r.Operation__c, a.Operation__c, 'Operation copied');
        System.assertEquals(String.valueOf(r.Changed_By__c), a.Changed_By__c, 'Changed by copied');
        System.assertEquals(r.Transaction_Id__c, a.Transaction_Id__c, 'Transaction id copied');
        System.assertEquals(r.CreatedDate, a.Original_Created_Date__c, 'Original CreatedDate preserved');
    }

    @IsTest
    static void retentionKeepsRecentRows() {
        // Cutoff is ~10 years ago, so none of the freshly-created rows qualify.
        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(3650), 200);
        Test.stopTest();

        System.assertEquals(
            5,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'Recent rows within the retention window should be kept'
        );
    }

    @IsTest
    static void schedulableTriggersBatch() {
        Test.startTest();
        new FieldHistoryArchiveBatch().execute((SchedulableContext) null);
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Custom_Field_History__c],
            'Scheduled run should archive and remove source rows'
        );
    }
}
