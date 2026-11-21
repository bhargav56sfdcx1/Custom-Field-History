@IsTest
private class FieldHistoryConfigProviderTest {
    private static void injectConfig() {
        FieldHistoryConfigProvider.configOverride = new List<Field_History_Config__mdt>{
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Name',
                Track_On_Create__c = true,
                Track_On_Update__c = true,
                Track_On_Delete__c = false,
                Track_On_Undelete__c = false,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Phone',
                Track_On_Create__c = false,
                Track_On_Update__c = true,
                Track_On_Delete__c = true,
                Track_On_Undelete__c = true,
                Active__c = true
            )
        };
        FieldHistoryConfigProvider.resetCache();
    }

    @IsTest
    static void buildsPerOperationSets() {
        injectConfig();

        FieldHistoryConfigProvider.ObjectHistoryConfig cfg = FieldHistoryConfigProvider.getObjectConfig('Account');

        System.assertNotEquals(null, cfg, 'Account should be tracked');
        System.assertEquals(2, cfg.allFields.size(), 'Both fields tracked');
        System.assert(cfg.createFields.contains('Name'), 'Name is tracked on create');
        System.assert(!cfg.createFields.contains('Phone'), 'Phone is not tracked on create');
        System.assert(cfg.updateFields.contains('Phone'), 'Phone is tracked on update');
        System.assert(cfg.deleteFields.contains('Phone'), 'Phone is tracked on delete');
        System.assert(!cfg.deleteFields.contains('Name'), 'Name is not tracked on delete');
    }

    @IsTest
    static void caseInsensitiveAndUnknownObjects() {
        injectConfig();

        System.assert(FieldHistoryConfigProvider.isObjectTracked('account'), 'Lookup is case insensitive');
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig('Contact'), 'Unconfigured object returns null');
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig(null), 'Null object returns null');
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig('  '), 'Blank object returns null');
    }

    @IsTest
    static void activeConfigsHonorOverride() {
        injectConfig();
        System.assertEquals(2, FieldHistoryConfigProvider.getActiveConfigs().size(), 'Override returned verbatim');
    }

    @IsTest
    static void ignoresBlankRows() {
        FieldHistoryConfigProvider.configOverride = new List<Field_History_Config__mdt>{
            new Field_History_Config__mdt(
                Object_API_Name__c = '',
                Field_API_Name__c = 'Name',
                Active__c = true
            )
        };
        FieldHistoryConfigProvider.resetCache();
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig('Account'), 'Blank object row is ignored');
    }
}
