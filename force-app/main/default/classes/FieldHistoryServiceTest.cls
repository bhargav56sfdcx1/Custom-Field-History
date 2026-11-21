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
                Field_API_Name__c = 'Name',
                Track_On_Create__c = true,
                Track_On_Update__c = true,
                Track_On_Delete__c = true,
                Track_On_Undelete__c = true,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Phone',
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
            SELECT Field_Name__c, New_Value__c, Old_Value__c, Operation__c
            FROM Custom_Field_History__c
            WHERE Operation__c = 'Create'
        ];
        System.assertEquals(2, logs.size(), 'Name and Phone should be captured on create');
        for (Custom_Field_History__c log : logs) {
            System.assertEquals(null, log.Old_Value__c, 'Create rows carry no old value');
            System.assertNotEquals(null, log.New_Value__c, 'Create rows carry the new value');
        }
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
            SELECT Field_Name__c, Old_Value__c, New_Value__c
            FROM Custom_Field_History__c
            WHERE Operation__c = 'Update'
        ];
        System.assertEquals(1, updates.size(), 'Only the changed field is captured');
        System.assertEquals('Phone', updates[0].Field_Name__c);
        System.assertEquals('111', updates[0].Old_Value__c);
        System.assertEquals('222', updates[0].New_Value__c);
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
            SELECT Field_Name__c, Old_Value__c FROM Custom_Field_History__c WHERE Operation__c = 'Delete'
        ];
        System.assertEquals(1, deletes.size(), 'Only Name is tracked on delete');
        System.assertEquals('Name', deletes[0].Field_Name__c);
        System.assertEquals('Acme', deletes[0].Old_Value__c);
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
            SELECT Field_Name__c, New_Value__c FROM Custom_Field_History__c WHERE Operation__c = 'Undelete'
        ];
        System.assertEquals(1, undeletes.size(), 'Only Name is tracked on undelete');
        System.assertEquals('Name', undeletes[0].Field_Name__c);
    }

    @IsTest
    static void isBulkSafeForTwoHundredRecords() {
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
