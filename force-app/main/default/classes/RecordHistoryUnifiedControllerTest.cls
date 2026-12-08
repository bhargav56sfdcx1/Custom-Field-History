@IsTest
private class RecordHistoryUnifiedControllerTest {

    @IsTest
    static void mergesAuditRowsAndHonorsFiltersAndSort() {
        Account account = new Account(Name = 'Unified History Co');
        insert account;
        account.Name = 'Unified History Co Revised';
        update account;

        Contact contact = new Contact(LastName = 'Unified', AccountId = account.Id);
        insert contact;

        Id me = UserInfo.getUserId();
        insert new List<Custom_Field_History__c>{
            new Custom_Field_History__c(
                Object_Name__c = 'Account',
                Record_Id__c = account.Id,
                Field_Name__c = 'Zebra',
                Field_Type__c = 'STRING',
                Old_Text_Value__c = 'old-z',
                New_Text_Value__c = 'new-z',
                Operation__c = 'Update',
                Changed_By__c = me,
                Change_Timestamp__c = Datetime.now().addMinutes(-5)
            ),
            new Custom_Field_History__c(
                Object_Name__c = 'Account',
                Record_Id__c = account.Id,
                Field_Name__c = 'Alpha',
                Field_Type__c = 'STRING',
                New_Text_Value__c = 'new-a',
                Operation__c = 'Create',
                Changed_By__c = me,
                Change_Timestamp__c = Datetime.now().addDays(-2)
            ),
            new Custom_Field_History__c(
                Object_Name__c = 'Contact',
                Record_Id__c = contact.Id,
                Field_Name__c = 'Email',
                Field_Type__c = 'EMAIL',
                New_Text_Value__c = 'a@b.com',
                Operation__c = 'Update',
                Changed_By__c = me,
                Change_Timestamp__c = Datetime.now()
            )
        };

        RecordHistoryUnifiedController.Filters filters = new RecordHistoryUnifiedController.Filters();
        RecordHistoryUnifiedController.HistoryPage page =
            RecordHistoryUnifiedController.getUnifiedHistory(account.Id, 'Account', filters, 50, null);

        System.assert(page.totalCount >= 2, 'Account audit rows are included');
        System.assert(fieldNames(page).contains('Zebra'));
        System.assert(fieldNames(page).contains('Alpha'));
        System.assert(!fieldNames(page).contains('Email'), 'Contact rows stay on the contact');
        System.assert(sources(page).contains(RecordHistoryUnifiedController.SOURCE_AUDIT));
        assertNewerFirst(page, 'Zebra', 'Alpha');

        filters.operation = 'Create';
        page = RecordHistoryUnifiedController.getUnifiedHistory(account.Id, 'Account', filters, 50, null);
        System.assert(fieldNames(page).contains('Alpha'));
        System.assert(!fieldNames(page).contains('Zebra'));
        for (RecordHistoryUnifiedController.HistoryRow row : page.rows) {
            System.assertEquals('Create', row.operation);
        }

        filters.operation = null;
        filters.sortField = 'fieldName';
        filters.sortDirection = 'asc';
        page = RecordHistoryUnifiedController.getUnifiedHistory(account.Id, 'Account', filters, 50, null);
        Integer alphaAt = indexOf(page, 'Alpha');
        Integer zebraAt = indexOf(page, 'Zebra');
        System.assert(alphaAt >= 0 && zebraAt > alphaAt, 'Field name ascending puts Alpha before Zebra');

        filters.sortField = null;
        filters.sortDirection = null;
        filters.userSearch = UserInfo.getName();
        page = RecordHistoryUnifiedController.getUnifiedHistory(account.Id, 'Account', filters, 1, null);
        System.assertEquals(1, page.rows.size());
        System.assertEquals(true, page.hasMore);
        RecordHistoryUnifiedController.HistoryPage nextPage =
            RecordHistoryUnifiedController.getUnifiedHistory(account.Id, 'Account', filters, 50, page.endCursor);
        System.assert(nextPage.rows.size() > 0);

        filters.userSearch = 'No Such Person Zzz';
        page = RecordHistoryUnifiedController.getUnifiedHistory(account.Id, 'Account', filters, 50, null);
        System.assertEquals(0, page.totalCount);

        filters.userSearch = null;
        filters.startDate = String.valueOf(Date.today().addDays(1));
        page = RecordHistoryUnifiedController.getUnifiedHistory(account.Id, 'Account', filters, 50, null);
        System.assert(!fieldNames(page).contains('Alpha'), 'A future start date drops the older audit row');

        page = RecordHistoryUnifiedController.getUnifiedHistory(contact.Id, 'Contact', null, 50, null);
        System.assertEquals('AccountHistory', RecordHistoryUnifiedController.historyObjectName('Account'));
        System.assertEquals('ContactHistory', RecordHistoryUnifiedController.historyObjectName('Contact'));
        System.assert(fieldNames(page).contains('Email'));
        System.assert(!fieldNames(page).contains('Zebra'));
    }

    @IsTest
    static void blankRecordIdThrows() {
        try {
            RecordHistoryUnifiedController.getUnifiedHistory(' ', null, null, 50, null);
            System.assert(false, 'A blank record id should fail');
        } catch (Exception e) {
            System.assert(true);
        }
    }

    private static Set<String> fieldNames(RecordHistoryUnifiedController.HistoryPage page) {
        Set<String> names = new Set<String>();
        for (RecordHistoryUnifiedController.HistoryRow row : page.rows) {
            names.add(row.fieldName);
        }
        return names;
    }

    private static Set<String> sources(RecordHistoryUnifiedController.HistoryPage page) {
        Set<String> values = new Set<String>();
        for (RecordHistoryUnifiedController.HistoryRow row : page.rows) {
            values.add(row.source);
        }
        return values;
    }

    private static Integer indexOf(RecordHistoryUnifiedController.HistoryPage page, String fieldName) {
        for (Integer i = 0; i < page.rows.size(); i++) {
            if (page.rows[i].fieldName == fieldName) {
                return i;
            }
        }
        return -1;
    }

    private static void assertNewerFirst(
        RecordHistoryUnifiedController.HistoryPage page,
        String newerField,
        String olderField
    ) {
        Integer newerAt = indexOf(page, newerField);
        Integer olderAt = indexOf(page, olderField);
        System.assert(newerAt >= 0 && olderAt > newerAt, newerField + ' is listed before ' + olderField);
    }
}
