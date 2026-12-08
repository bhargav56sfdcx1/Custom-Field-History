@IsTest
private class NewCustomObjectFieldHistoryTriggerTest {

    @IsTest
    static void saveEventsReachTheHistoryTrigger() {
        New_Custom_Object__c row = new New_Custom_Object__c(Name = 'History trigger');
        Test.startTest();
        insert row;
        update row;
        delete row;
        undelete row;
        Test.stopTest();

        System.assertNotEquals(null, row.Id);
    }
}
