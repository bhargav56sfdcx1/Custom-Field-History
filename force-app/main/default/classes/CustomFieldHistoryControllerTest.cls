@IsTest
private class CustomFieldHistoryControllerTest {

    private static final String REC_A = '001000000000001AAA';
    private static final String REC_B = '001000000000002AAA';

    private static void seed() {
        List<Custom_Field_History__c> logs = new List<Custom_Field_History__c>();
        Id me = UserInfo.getUserId();
        // 6 rows for REC_A (Account), 2 for REC_B (Contact), distinct timestamps.
        for (Integer i = 0; i < 6; i++) {
            logs.add(new Custom_Field_History__c(
                Object_Name__c = 'Account',
                Record_Id__c = REC_A,
                Field_Name__c = 'Name',
                Field_Type__c = 'STRING',
                Old_Text_Value__c = 'Old ' + i,
                New_Text_Value__c = 'New ' + i,
                Operation__c = 'Update',
                Changed_By__c = me,
                Change_Timestamp__c = Datetime.now().addMinutes(-i),
                Transaction_Id__c = 'TXN-A'
            ));
        }
        for (Integer i = 0; i < 2; i++) {
            logs.add(new Custom_Field_History__c(
                Object_Name__c = 'Contact',
                Record_Id__c = REC_B,
                Field_Name__c = 'Email',
                Field_Type__c = 'EMAIL',
                Old_Text_Value__c = null,
                New_Text_Value__c = 'a@b.com',
                Operation__c = 'Create',
                Changed_By__c = me,
                Change_Timestamp__c = Datetime.now().addMinutes(-10 - i),
                Transaction_Id__c = 'TXN-B'
            ));
        }
        insert logs;
    }

    @IsTest
    static void getObjectNamesReturnsDistinct() {
        seed();
        Test.startTest();
        List<String> names = CustomFieldHistoryController.getObjectNames();
        Test.stopTest();
        System.assert(names.contains('Account'), 'Account expected');
        System.assert(names.contains('Contact'), 'Contact expected');
        System.assertEquals(2, names.size(), 'Only two distinct objects');
    }

    @IsTest
    static void fieldNamesHideSystemDates() {
        insert new List<Custom_Field_History__c>{
            new Custom_Field_History__c(
                Object_Name__c = 'Widget__c',
                Record_Id__c = REC_A,
                Field_Name__c = 'CreatedDate',
                Field_Type__c = 'DATETIME',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now(),
                Transaction_Id__c = 'TXN-D'
            ),
            new Custom_Field_History__c(
                Object_Name__c = 'Widget__c',
                Record_Id__c = REC_A,
                Field_Name__c = 'LastModifiedById',
                Field_Type__c = 'REFERENCE',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now(),
                Transaction_Id__c = 'TXN-D'
            ),
            new Custom_Field_History__c(
                Object_Name__c = 'Widget__c',
                Record_Id__c = REC_A,
                Field_Name__c = 'Id',
                Field_Type__c = 'ID',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now(),
                Transaction_Id__c = 'TXN-D'
            ),
            new Custom_Field_History__c(
                Object_Name__c = 'Widget__c',
                Record_Id__c = REC_A,
                Field_Name__c = 'IsDeleted',
                Field_Type__c = 'BOOLEAN',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now(),
                Transaction_Id__c = 'TXN-D'
            ),
            new Custom_Field_History__c(
                Object_Name__c = 'Widget__c',
                Record_Id__c = REC_A,
                Field_Name__c = 'LastReferencedDate',
                Field_Type__c = 'DATETIME',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now(),
                Transaction_Id__c = 'TXN-D'
            ),
            new Custom_Field_History__c(
                Object_Name__c = 'Widget__c',
                Record_Id__c = REC_A,
                Field_Name__c = 'Status__c',
                Field_Type__c = 'PICKLIST',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = Datetime.now(),
                Transaction_Id__c = 'TXN-D'
            )
        };
        List<String> fields = CustomFieldHistoryController.getFieldNames('Widget__c');
        System.assertEquals(new List<String>{ 'Status__c' }, fields);
    }

    @IsTest
    static void blankObjectReturnsNoFieldNames() {
        System.assertEquals(0, CustomFieldHistoryController.getFieldNames(null).size());
        System.assertEquals(0, CustomFieldHistoryController.getFieldNames('').size());
    }

    @IsTest
    static void recordHistoryPagesWithCursor() {
        seed();
        Test.startTest();
        CustomFieldHistoryController.HistoryPage first =
            CustomFieldHistoryController.getRecordHistory(REC_A, 4, null);
        System.assertEquals(6, first.totalCount, 'Total should count all REC_A rows');
        System.assertEquals(4, first.rows.size(), 'First page should be full');
        System.assertEquals(true, first.hasMore, 'More rows remain');
        System.assertNotEquals(null, first.endCursor, 'Cursor should be returned');

        CustomFieldHistoryController.HistoryPage second =
            CustomFieldHistoryController.getRecordHistory(REC_A, 4, first.endCursor);
        System.assertEquals(2, second.rows.size(), 'Second page holds the remainder');
        System.assertEquals(false, second.hasMore, 'No more rows');
        System.assertEquals(null, second.totalCount, 'Count only computed on first page');
        Test.stopTest();

        // Newest first ordering.
        System.assert(
            first.rows[0].changeTimestamp >= first.rows[1].changeTimestamp,
            'Rows should be newest-first'
        );
    }

    @IsTest
    static void blankRecordIdThrows() {
        Test.startTest();
        try {
            CustomFieldHistoryController.getRecordHistory('', 50, null);
            System.assert(false, 'Expected an exception');
        } catch (Exception e) {
            System.assert(true);
        }
        Test.stopTest();
    }

    @IsTest
    static void allHistoryHonorsObjectFilter() {
        seed();
        CustomFieldHistoryController.Filters f = new CustomFieldHistoryController.Filters();
        f.objectName = 'Contact';
        Test.startTest();
        CustomFieldHistoryController.HistoryPage page =
            CustomFieldHistoryController.getAllHistory(f, 50, null);
        Test.stopTest();
        System.assertEquals(2, page.totalCount, 'Only Contact rows match');
        for (CustomFieldHistoryController.HistoryRow r : page.rows) {
            System.assertEquals('Contact', r.objectName, 'Filter leaked another object');
        }
    }

    @IsTest
    static void allHistoryHonorsDateAndUserFilter() {
        seed();
        CustomFieldHistoryController.Filters f = new CustomFieldHistoryController.Filters();
        f.userSearch = UserInfo.getName();
        f.startDate = String.valueOf(Date.today());
        f.endDate = String.valueOf(Date.today());
        Test.startTest();
        CustomFieldHistoryController.HistoryPage page =
            CustomFieldHistoryController.getAllHistory(f, 50, null);
        Test.stopTest();
        System.assertEquals(8, page.totalCount, 'All 8 rows are today by current user');
    }

    @IsTest
    static void allHistoryHonorsMultipleFieldFilter() {
        seed();
        insert new Custom_Field_History__c(
            Object_Name__c = 'Account',
            Record_Id__c = REC_A,
            Field_Name__c = 'Phone',
            Field_Type__c = 'PHONE',
            Old_Text_Value__c = '111',
            New_Text_Value__c = '222',
            Operation__c = 'Update',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = Datetime.now(),
            Transaction_Id__c = 'TXN-P'
        );
        CustomFieldHistoryController.Filters f = new CustomFieldHistoryController.Filters();
        f.objectName = 'Account';
        f.fieldNames = new List<String>{ 'Phone', 'Phone', '  ' };
        Test.startTest();
        CustomFieldHistoryController.HistoryPage page =
            CustomFieldHistoryController.getAllHistory(f, 50, null);
        List<String> fields = CustomFieldHistoryController.getFieldNames('Account');
        Test.stopTest();
        System.assertEquals(1, page.totalCount, 'Only the Phone row matches');
        System.assertEquals('Phone', page.rows[0].fieldName);
        System.assert(fields.contains('Name') || fields.contains('Phone'), 'Account fields are returned');
    }

    @IsTest
    static void allHistoryHonorsOperationFilter() {
        seed();
        CustomFieldHistoryController.Filters f = new CustomFieldHistoryController.Filters();
        f.operation = 'Create';
        Test.startTest();
        CustomFieldHistoryController.HistoryPage page =
            CustomFieldHistoryController.getAllHistory(f, 50, null);
        Test.stopTest();
        System.assertEquals(2, page.totalCount, 'Only the two Contact creates match');
        for (CustomFieldHistoryController.HistoryRow r : page.rows) {
            System.assertEquals('Create', r.operation);
        }
    }

    @IsTest
    static void emptyResultIsSafe() {
        CustomFieldHistoryController.Filters f = new CustomFieldHistoryController.Filters();
        f.objectName = 'Lead';
        Test.startTest();
        CustomFieldHistoryController.HistoryPage page =
            CustomFieldHistoryController.getAllHistory(f, 50, null);
        Test.stopTest();
        System.assertEquals(0, page.totalCount, 'No Lead rows');
        System.assertEquals(0, page.rows.size(), 'No rows');
        System.assertEquals(false, page.hasMore, 'No more');
        System.assertEquals(null, page.endCursor, 'No cursor');
    }
}
