@IsTest
private class FieldHistoryConfigProviderTest {

    private static void injectConfig() {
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
                Track_On_Delete__c = false,
                Track_On_Undelete__c = false,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Phone',
                Object_Enabled__c = true,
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
    static void activeConfigsHonorOverrideAndSkipSentinel() {
        injectConfig();
        System.assertEquals(2, FieldHistoryConfigProvider.getActiveConfigs().size(),
            'Active field rows only — sentinel excluded');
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
        System.assert(!cfg.allFields.contains(FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD),
            'Sentinel is not treated as a tracked field');
    }

    @IsTest
    static void caseInsensitiveAndUnknownObjects() {
        injectConfig();

        System.assert(FieldHistoryConfigProvider.isObjectTracked('account'), 'Lookup is case insensitive');
        System.assert(FieldHistoryConfigProvider.isObjectEnabled('Account'), 'Enabled by default');
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig('Contact'), 'Unconfigured object returns null');
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig(null), 'Null object returns null');
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig('  '), 'Blank object returns null');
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

    @IsTest
    static void objectKillSwitchDisablesTracking() {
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
            )
        };
        FieldHistoryConfigProvider.resetCache();

        System.assertEquals(false, FieldHistoryConfigProvider.isObjectEnabled('Account'),
            'Sentinel Object_Enabled__c = false kills the object');
        System.assertEquals(null, FieldHistoryConfigProvider.getObjectConfig('Account'),
            'No config returned while object is stopped');
        System.assertEquals(false, FieldHistoryConfigProvider.isObjectTracked('Account'));
    }

    @IsTest
    static void systemFieldsMatchObjectReference() {
        System.assert(FieldHistoryConfigProvider.isSystemField('Id'));
        System.assert(FieldHistoryConfigProvider.isSystemField('IsDeleted'));
        System.assert(FieldHistoryConfigProvider.isSystemField('CreatedById'));
        System.assert(FieldHistoryConfigProvider.isSystemField('CreatedDate'));
        System.assert(FieldHistoryConfigProvider.isSystemField('LastModifiedById'));
        System.assert(FieldHistoryConfigProvider.isSystemField('LastModifiedDate'));
        System.assert(FieldHistoryConfigProvider.isSystemField('SystemModstamp'));
        System.assert(FieldHistoryConfigProvider.isSystemField('LastReferencedDate'));
        System.assert(FieldHistoryConfigProvider.isSystemField('LastViewedDate'));
        System.assert(!FieldHistoryConfigProvider.isSystemField('Name'));
        System.assert(!FieldHistoryConfigProvider.isSystemField(null));
    }
}
