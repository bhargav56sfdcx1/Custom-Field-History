/**
 * End-to-end tests for the generic capture engine. Each test injects a
 * deterministic configuration, performs DML on Account (via
 * AccountFieldHistoryTrigger), and asserts that the correct
 * Custom_Field_History__c rows are produced once the Field_History_Event__e
 * platform events are delivered at Test.stopTest().
 */
@IsTest
private class FieldHistoryServiceTest {
    private static void injectAccountConfig() {
        FieldHistoryConfigProvider.configOverride = new List<Field_History_Config__mdt>{
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD,
                Object_Enabled__c = true,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Name',
                Object_Enabled__c = true,
                Track_On_Create__c = true,
                Track_On_Update__c = true,
                Track_On_Delete__c = true,
                Track_On_Undelete__c = true,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Phone',
                Object_Enabled__c = true,
                Track_On_Create__c = true,
                Track_On_Update__c = true,
                Track_On_Delete__c = false,
                Track_On_Undelete__c = false,
                Active__c = true
            )
        };
        FieldHistoryConfigProvider.resetCache();
    }

    private static void injectAccountConfigDisabled() {
        FieldHistoryConfigProvider.configOverride = new List<Field_History_Config__mdt>{
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD,
                Object_Enabled__c = false,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Name',
                Object_Enabled__c = true,
                Track_On_Create__c = true,
                Track_On_Update__c = true,
                Track_On_Delete__c = true,
                Track_On_Undelete__c = true,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Phone',
                Object_Enabled__c = true,
                Track_On_Create__c = true,
                Track_On_Update__c = true,
                Track_On_Delete__c = false,
                Track_On_Undelete__c = false,
                Active__c = true
            )
        };
        FieldHistoryConfigProvider.resetCache();
    }

    @IsTest
    static void capturesCreate() {
        injectAccountConfig();

        Test.startTest();
        insert new Account(Name = 'Acme', Phone = '111');
        Test.stopTest();

        List<Custom_Field_History__c> logs = [
            SELECT Field_Name__c, Field_Type__c, New_Text_Value__c, Old_Text_Value__c, Operation__c
            FROM Custom_Field_History__c
            WHERE Operation__c = 'Create'
        ];
        System.assertEquals(2, logs.size(), 'Name and Phone should be captured on create');
        for (Custom_Field_History__c log : logs) {
            System.assertEquals(null, log.Old_Text_Value__c, 'Create rows carry no old value');
            System.assertNotEquals(null, log.New_Text_Value__c, 'Create rows carry the new value');
            System.assert(
                log.Field_Type__c == 'STRING' || log.Field_Type__c == 'PHONE',
                'Field type is stored from the source field'
            );
        }
    }

    @IsTest
    static void objectKillSwitchSkipsCapture() {
        injectAccountConfigDisabled();
        FieldHistoryService.publishedEventCount = 0;

        Test.startTest();
        insert new Account(Name = 'Acme', Phone = '111');
        Integer eventsPublished = FieldHistoryService.publishedEventCount;
        Test.stopTest();

        System.assertEquals(0, eventsPublished, 'No platform event when object tracking is stopped');
        System.assertEquals(0, [SELECT COUNT() FROM Custom_Field_History__c],
            'No history rows when Object_Enabled__c is false');
    }

    @IsTest
    static void capturesOnlyChangedFieldsOnUpdate() {
        injectAccountConfig();
        Account acc = new Account(Name = 'Acme', Phone = '111');
        insert acc;

        Test.startTest();
        acc.Phone = '222'; // Only Phone changes.
        update acc;
        Test.stopTest();

        List<Custom_Field_History__c> updates = [
            SELECT Field_Name__c, Old_Text_Value__c, New_Text_Value__c
            FROM Custom_Field_History__c
            WHERE Operation__c = 'Update'
        ];
        System.assertEquals(1, updates.size(), 'Only the changed field is captured');
        System.assertEquals('Phone', updates[0].Field_Name__c);
        System.assertEquals('111', updates[0].Old_Text_Value__c);
        System.assertEquals('222', updates[0].New_Text_Value__c);
    }

    @IsTest
    static void capturesDeleteRespectingConfig() {
        injectAccountConfig();
        Account acc = new Account(Name = 'Acme', Phone = '111');
        insert acc;

        Test.startTest();
        delete acc;
        Test.stopTest();

        List<Custom_Field_History__c> deletes = [
            SELECT Field_Name__c, Old_Text_Value__c FROM Custom_Field_History__c WHERE Operation__c = 'Delete'
        ];
        System.assertEquals(1, deletes.size(), 'Only Name is tracked on delete');
        System.assertEquals('Name', deletes[0].Field_Name__c);
        System.assertEquals('Acme', deletes[0].Old_Text_Value__c);
    }

    @IsTest
    static void capturesUndeleteRespectingConfig() {
        injectAccountConfig();
        Account acc = new Account(Name = 'Acme', Phone = '111');
        insert acc;
        delete acc;

        Test.startTest();
        undelete acc;
        Test.stopTest();

        List<Custom_Field_History__c> undeletes = [
            SELECT Field_Name__c, New_Text_Value__c FROM Custom_Field_History__c WHERE Operation__c = 'Undelete'
        ];
        System.assertEquals(1, undeletes.size(), 'Only Name is tracked on undelete');
        System.assertEquals('Name', undeletes[0].Field_Name__c);
    }

    @IsTest
    static void oneHundredUpdatesPublishExactlyOneEvent() {
        // 100 records updated in one DML = ONE platform event for the whole batch,
        // which the event trigger fans back out into 100 Custom_Field_History__c rows.
        injectAccountConfig();
        FieldHistoryService.publishedEventCount = 0;

        List<Account> accounts = new List<Account>();
        for (Integer i = 0; i < 100; i++) {
            accounts.add(new Account(Name = 'Acct ' + i, Phone = '100' + i));
        }
        insert accounts;
        FieldHistoryService.publishedEventCount = 0; // Ignore create-side publishes.

        Test.startTest();
        for (Account a : accounts) {
            a.Phone = '999' + a.Phone;
        }
        update accounts;
        // Count events published during the update (before stopTest delivers them).
        Integer eventsPublished = FieldHistoryService.publishedEventCount;
        Test.stopTest();

        System.assertEquals(1, eventsPublished, '100-record update must publish exactly ONE platform event');
        System.assertEquals(
            100,
            [SELECT COUNT() FROM Custom_Field_History__c WHERE Operation__c = 'Update'],
            'Event processor fans the single event into one history row per record'
        );
    }

    @IsTest
    static void isBulkSafeForTwoHundredRecords() {
        // The whole 200-record batch is aggregated into a single platform event
        // (default payload limit comfortably fits 200 single-field changes), and
        // fanned back out into 200 history rows.
        injectAccountConfig();
        List<Account> accounts = new List<Account>();
        for (Integer i = 0; i < 200; i++) {
            accounts.add(new Account(Name = 'Acct ' + i, Phone = '100' + i));
        }
        insert accounts;

        Test.startTest();
        for (Account a : accounts) {
            a.Phone = '999' + a.Phone;
        }
        update accounts;
        Test.stopTest();

        Integer updateRows = [SELECT COUNT() FROM Custom_Field_History__c WHERE Operation__c = 'Update'];
        System.assertEquals(200, updateRows, 'One update row per record (only Phone changed)');
    }

    @IsTest
    static void chunksLargePayloadButCapturesEveryChange() {
        // Force a tiny payload limit so the batch must be split across several
        // events, then prove that every change is still captured intact.
        injectAccountConfig();
        FieldHistoryService.maxPayloadChars = 200;

        List<Account> accounts = new List<Account>();
        for (Integer i = 0; i < 25; i++) {
            accounts.add(new Account(Name = 'Acct ' + i, Phone = '100' + i));
        }
        insert accounts;

        Test.startTest();
        for (Account a : accounts) {
            a.Phone = '999' + a.Phone;
        }
        update accounts;
        Test.stopTest();

        Integer updateRows = [SELECT COUNT() FROM Custom_Field_History__c WHERE Operation__c = 'Update'];
        System.assertEquals(25, updateRows, 'All changes captured even when the payload is chunked across events');
    }

    @IsTest
    static void ignoresUnconfiguredObjects() {
        // No config injected for Contact -> no rows, no exceptions.
        FieldHistoryConfigProvider.configOverride = new List<Field_History_Config__mdt>();
        FieldHistoryConfigProvider.resetCache();

        Test.startTest();
        insert new Contact(LastName = 'Nobody');
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Custom_Field_History__c], 'Unconfigured objects are skipped');
    }
}
