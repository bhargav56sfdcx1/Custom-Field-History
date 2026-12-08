@IsTest
private class FieldHistoryArchiveListControllerTest {

    @IsTest
    static void rowShowsTheSameValuesAsTheLiveHistoryView() {
        Custom_Field_History_Archive__b row = new Custom_Field_History_Archive__b(
            Object_Name__c = 'Account',
            Record_Id__c = '001000000000001AAA',
            Field_Name__c = 'Name',
            Field_Type__c = 'STRING',
            Operation__c = 'Update',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = Datetime.newInstance(2026, 11, 29, 9, 30, 0),
            Transaction_Id__c = 'tx-1',
            Old_Text_Value__c = 'Old name',
            New_Text_Value__c = 'New name'
        );

        FieldHistoryArchiveListController.HistoryRow view = FieldHistoryArchiveListController.toRow(
            row,
            new Map<String, String>{ UserInfo.getUserId() => 'Ada Admin' }
        );

        System.assertEquals('Account', view.objectName);
        System.assertEquals('001000000000001AAA', view.recordId);
        System.assertEquals('/001000000000001AAA', view.recordUrl);
        System.assertEquals('Name', view.fieldName);
        System.assertEquals('Old name', view.oldValue);
        System.assertEquals('New name', view.newValue);
        System.assertEquals('Ada Admin', view.changedByName);
        System.assertEquals('/' + UserInfo.getUserId(), view.changedByUrl);
        System.assertEquals('tx-1', view.transactionId);
    }

    @IsTest
    static void batchRunDetailsAppearAsTheNewValue() {
        Custom_Field_History_Archive__b row = new Custom_Field_History_Archive__b(
            Object_Name__c = 'Archive Job',
            Record_Id__c = UserInfo.getUserId(),
            Field_Name__c = 'Batch Run Details',
            Change_Timestamp__c = System.now(),
            Batch_Run_Details__c = 'Run at: 29 Nov 09:30'
        );

        FieldHistoryArchiveListController.HistoryRow view =
            FieldHistoryArchiveListController.toRow(row, new Map<String, String>());

        System.assertEquals(null, view.recordUrl);
        System.assertEquals('Run at: 29 Nov 09:30', view.newValue);
    }

    @IsTest
    static void unknownObjectReturnsAnEmptyPage() {
        FieldHistoryArchiveListController.Filters filters = new FieldHistoryArchiveListController.Filters();
        filters.objectName = 'No_Such_Object__c';

        FieldHistoryArchiveListController.HistoryPage page =
            FieldHistoryArchiveListController.getArchiveHistory(filters, 50, null);

        System.assertEquals(0, page.rows.size());
        System.assertEquals(false, page.hasMore);
        System.assertEquals(0, page.totalCount);
    }

    @IsTest
    static void operationFilterKeepsOnlyThatOperation() {
        FieldHistoryArchiveListController.Filters filters = new FieldHistoryArchiveListController.Filters();
        filters.objectName = 'Account';
        filters.operation = 'Create';

        FieldHistoryArchiveListController.HistoryPage page =
            FieldHistoryArchiveListController.getArchiveHistory(filters, 50, null);

        for (FieldHistoryArchiveListController.HistoryRow row : page.rows) {
            System.assertEquals('Create', row.operation);
        }
    }

    @IsTest
    static void unknownUserReturnsAnEmptyPage() {
        FieldHistoryArchiveListController.Filters filters = new FieldHistoryArchiveListController.Filters();
        filters.objectName = 'Account';
        filters.userSearch = 'zzzz-no-such-person-xyz';

        FieldHistoryArchiveListController.HistoryPage page =
            FieldHistoryArchiveListController.getArchiveHistory(filters, 50, null);

        System.assertEquals(0, page.rows.size());
        System.assertEquals(0, page.totalCount);
    }
}
