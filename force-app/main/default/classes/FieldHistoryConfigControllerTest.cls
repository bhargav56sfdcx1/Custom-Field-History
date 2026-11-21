@IsTest
private class FieldHistoryConfigControllerTest {
    @IsTest
    static void returnsTrackableObjects() {
        List<FieldHistoryConfigController.SelectOption> objects = FieldHistoryConfigController.getTrackableObjects();
        System.assert(!objects.isEmpty(), 'At least standard objects should be returned');

        Boolean accountFound = false;
        for (FieldHistoryConfigController.SelectOption opt : objects) {
            if (opt.value == 'Account') {
                accountFound = true;
                break;
            }
        }
        System.assert(accountFound, 'Account should be trackable');
    }

    @IsTest
    static void returnsObjectFields() {
        List<FieldHistoryConfigController.FieldOption> fields = FieldHistoryConfigController.getObjectFields('Account');
        System.assert(!fields.isEmpty(), 'Account should expose fields');
        System.assertEquals(new List<FieldHistoryConfigController.FieldOption>(), FieldHistoryConfigController.getObjectFields(''), 'Blank object yields empty list');
    }

    @IsTest
    static void unknownObjectFieldsThrows() {
        Boolean thrown = false;
        try {
            FieldHistoryConfigController.getObjectFields('ThisObjectDoesNotExist__c');
        } catch (Exception e) {
            thrown = true;
        }
        System.assert(thrown, 'Unknown object should raise an error');
    }

    @IsTest
    static void returnsExistingConfigs() {
        // Sample CMDT records ship with the package.
        List<FieldHistoryConfigController.ConfigWrapper> configs = FieldHistoryConfigController.getExistingConfigs();
        System.assertNotEquals(null, configs, 'Config list should never be null');
    }

    @IsTest
    static void saveConfigsIsNoOpInTest() {
        FieldHistoryConfigController.ConfigWrapper w = new FieldHistoryConfigController.ConfigWrapper();
        w.objectApiName = 'Account';
        w.fieldApiName = 'Fax';
        w.trackOnCreate = true;
        w.trackOnUpdate = true;
        w.trackOnDelete = false;
        w.trackOnUndelete = false;
        w.active = true;

        String payload = JSON.serialize(new List<FieldHistoryConfigController.ConfigWrapper>{ w });

        Test.startTest();
        Id jobId = FieldHistoryConfigController.saveConfigs(payload);
        Test.stopTest();

        System.assertEquals(null, jobId, 'Metadata deployment is skipped in test context');
    }

    @IsTest
    static void saveConfigsRejectsEmptyPayload() {
        Boolean thrown = false;
        try {
            FieldHistoryConfigController.saveConfigs('[]');
        } catch (Exception e) {
            thrown = true;
        }
        System.assert(thrown, 'Empty payload should be rejected');
    }

    @IsTest
    static void buildsSafeDeveloperName() {
        String dn = FieldHistoryConfigController.buildDeveloperName('Account', 'Weird Field!!name');
        System.assert(dn.length() <= 40, 'Developer name respects length limit');
        System.assert(Pattern.matches('[a-zA-Z0-9_]+', dn), 'Developer name is alphanumeric/underscore only');

        String longName = FieldHistoryConfigController.buildDeveloperName(
            'VeryLongCustomObjectName__c', 'AnEvenLongerCustomFieldApiName__c'
        );
        System.assert(longName.length() <= 40, 'Long names are truncated');
    }
}
