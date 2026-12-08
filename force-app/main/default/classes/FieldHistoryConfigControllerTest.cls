@IsTest
private class FieldHistoryConfigControllerTest {

    private static String lastDeleteBody;

    @IsTest
    static void returnsTrackableObjects() {
        FieldHistoryConfigController.objectListOverride = new List<Field_History_Object__mdt>{
            new Field_History_Object__mdt(
                Object_API_Name__c = 'Account',
                Action__c = 'Include',
                Active__c = true
            ),
            new Field_History_Object__mdt(
                Object_API_Name__c = 'Contact',
                Action__c = 'Include',
                Active__c = false
            ),
            new Field_History_Object__mdt(
                Object_API_Name__c = 'Custom_Field_History__c',
                Action__c = 'Exclude',
                Active__c = true
            )
        };

        List<FieldHistoryConfigController.SelectOption> objects = FieldHistoryConfigController.getTrackableObjects();
        Set<String> values = new Set<String>();
        for (FieldHistoryConfigController.SelectOption opt : objects) {
            values.add(opt.value);
        }

        System.assert(values.contains('Account'), 'Included standard objects are offered');
        System.assert(!values.contains('Contact'), 'Inactive include rows are ignored');
        System.assert(!values.contains('Product2'), 'Standard objects need an Include row');
        System.assert(!values.contains('ApprovalWorkItem'), 'Approval Work Item is not an included standard object');
        System.assert(!values.contains('ProcessInstanceWorkitem'), 'Approval Request is not an included standard object');
        System.assert(!values.contains('Custom_Field_History__c'), 'An Exclude row hides a custom object');
        System.assert(values.contains('Field_History_Log__c'), 'Other custom objects stay available');
    }

    @IsTest
    static void objectListReadsCustomMetadata() {
        FieldHistoryConfigController.objectListOverride = null;
        List<FieldHistoryConfigController.SelectOption> objects = FieldHistoryConfigController.getTrackableObjects();
        System.assertNotEquals(null, objects, 'Object list should never be null');
        for (FieldHistoryConfigController.SelectOption opt : objects) {
            System.assertNotEquals('ApprovalWorkItem', opt.value, 'Approval Work Item is not on the standard list');
        }
    }

    @IsTest
    static void configuredObjectsComeFromFieldHistoryConfig() {
        FieldHistoryConfigProvider.configOverride = new List<Field_History_Config__mdt>{
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Name',
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Contact',
                Field_API_Name__c = 'Email',
                Active__c = false
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Lead',
                Field_API_Name__c = '*',
                Object_Enabled__c = true,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Case',
                Field_API_Name__c = 'Subject',
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Case',
                Field_API_Name__c = '*',
                Object_Enabled__c = false,
                Active__c = true
            )
        };
        FieldHistoryConfigProvider.resetCache();

        Set<String> values = new Set<String>();
        for (FieldHistoryConfigController.SelectOption opt : FieldHistoryConfigController.getConfiguredObjects()) {
            values.add(opt.value);
        }
        System.assertEquals(new Set<String>{ 'Account' }, values);
    }

    @IsTest
    static void returnsObjectFields() {
        List<FieldHistoryConfigController.FieldOption> fields = FieldHistoryConfigController.getObjectFields('Account');
        System.assert(!fields.isEmpty(), 'Account should expose fields');
        Set<String> hidden = new Set<String>{
            'Id', 'IsDeleted', 'CreatedById', 'CreatedDate', 'LastModifiedById',
            'LastModifiedDate', 'SystemModstamp', 'LastReferencedDate', 'LastViewedDate',
            'Description'
        };
        Set<String> values = new Set<String>();
        for (FieldHistoryConfigController.FieldOption field : fields) {
            System.assert(!hidden.contains(field.value), field.value + ' should not be selectable');
            values.add(field.value);
        }
        System.assert(values.contains('Name') || FieldHistoryConfigController.isStandardHistoryEnabled('Account', 'Name'),
            'Name is listed unless Salesforce field history already tracks it');
        for (FieldHistoryConfigController.FieldOption field : fields) {
            System.assertEquals(
                FieldHistoryConfigController.isStandardHistoryEnabled('Account', field.value),
                field.standardHistory,
                field.value
            );
        }
        System.assertEquals(new List<FieldHistoryConfigController.FieldOption>(), FieldHistoryConfigController.getObjectFields(''), 'Blank object yields empty list');
    }

    @IsTest
    static void saveRejectsFieldsAlreadyInStandardHistory() {
        String tracked;
        for (FieldDefinition field : [
            SELECT QualifiedApiName
            FROM FieldDefinition
            WHERE EntityDefinition.QualifiedApiName = 'Account'
            AND IsFieldHistoryTracked = true
            LIMIT 1
        ]) {
            tracked = field.QualifiedApiName;
            if (tracked != null && tracked.contains('.')) {
                tracked = tracked.substringAfterLast('.');
            }
        }
        if (tracked == null) {
            System.assertEquals(false, FieldHistoryConfigController.isStandardHistoryEnabled('Account', 'Name'));
            return;
        }

        FieldHistoryConfigController.ConfigWrapper activeRow = new FieldHistoryConfigController.ConfigWrapper();
        activeRow.objectApiName = 'Account';
        activeRow.fieldApiName = tracked;
        activeRow.active = true;
        activeRow.isObjectSentinel = false;

        try {
            FieldHistoryConfigController.saveConfigs(
                JSON.serialize(new List<FieldHistoryConfigController.ConfigWrapper>{ activeRow })
            );
            System.assert(false, 'A Salesforce history field should be rejected');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains(tracked), e.getMessage());
        }

        FieldHistoryConfigController.ConfigWrapper inactiveRow = new FieldHistoryConfigController.ConfigWrapper();
        inactiveRow.objectApiName = 'Account';
        inactiveRow.fieldApiName = tracked;
        inactiveRow.active = false;
        inactiveRow.isObjectSentinel = false;
        System.assertEquals(
            null,
            FieldHistoryConfigController.saveConfigs(
                JSON.serialize(new List<FieldHistoryConfigController.ConfigWrapper>{ inactiveRow })
            ),
            'An inactive row can be saved so the field can be removed'
        );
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
        w.objectEnabled = true;
        w.isObjectSentinel = false;

        FieldHistoryConfigController.ConfigWrapper sentinel = new FieldHistoryConfigController.ConfigWrapper();
        sentinel.objectApiName = 'Account';
        sentinel.fieldApiName = FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD;
        sentinel.objectEnabled = true;
        sentinel.isObjectSentinel = true;
        sentinel.active = true;

        String payload = JSON.serialize(
            new List<FieldHistoryConfigController.ConfigWrapper>{ w, sentinel }
        );

        Test.startTest();
        Id jobId = FieldHistoryConfigController.saveConfigs(payload);
        Test.stopTest();

        System.assertEquals(null, jobId, 'Metadata deployment is skipped in test context');
    }

    @IsTest
    static void deleteConfigRemovesTheMetadataRecord() {
        Test.setMock(HttpCalloutMock.class, new MetadataDeleteMock(true));
        Test.startTest();
        FieldHistoryConfigController.deleteConfig('Account_Name');
        Test.stopTest();
        System.assert(lastDeleteBody.contains('Field_History_Config.Account_Name'));
        System.assert(lastDeleteBody.contains('<met:type>CustomMetadata</met:type>'));
    }

    @IsTest
    static void deleteConfigReportsAMetadataFailure() {
        Test.setMock(HttpCalloutMock.class, new MetadataDeleteMock(false));
        Boolean thrown = false;
        try {
            FieldHistoryConfigController.deleteConfig('Account_Name');
        } catch (Exception e) {
            thrown = true;
        }
        System.assert(thrown, 'A failed metadata delete is reported');
    }

    @IsTest
    static void deleteConfigRejectsABlankName() {
        Boolean thrown = false;
        try {
            FieldHistoryConfigController.deleteConfig(' ');
        } catch (Exception e) {
            thrown = true;
        }
        System.assert(thrown, 'A blank developer name cannot delete metadata');
    }

    @IsTest
    static void saveObjectSentinelKillSwitch() {
        FieldHistoryConfigController.ConfigWrapper sentinel = new FieldHistoryConfigController.ConfigWrapper();
        sentinel.objectApiName = 'Account';
        sentinel.fieldApiName = FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD;
        sentinel.objectEnabled = false;
        sentinel.isObjectSentinel = true;
        sentinel.active = true;

        Test.startTest();
        Id jobId = FieldHistoryConfigController.saveConfigs(
            JSON.serialize(new List<FieldHistoryConfigController.ConfigWrapper>{ sentinel })
        );
        Test.stopTest();

        System.assertEquals(null, jobId, 'Sentinel save is a no-op in tests');
    }

    @IsTest
    static void saveEnabledObjectRequiresAField() {
        FieldHistoryConfigController.ConfigWrapper sentinel = new FieldHistoryConfigController.ConfigWrapper();
        sentinel.objectApiName = 'Account';
        sentinel.fieldApiName = FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD;
        sentinel.objectEnabled = true;
        sentinel.isObjectSentinel = true;
        sentinel.active = true;

        try {
            FieldHistoryConfigController.saveConfigs(
                JSON.serialize(new List<FieldHistoryConfigController.ConfigWrapper>{ sentinel })
            );
            System.assert(false, 'Enabled audit trail without a field should be rejected');
        } catch (AuraHandledException e) {
            System.assert(
                e.getMessage().contains('at least one field'),
                e.getMessage()
            );
        }
    }

    @IsTest
    static void saveEnabledObjectRejectsInactiveFieldsOnly() {
        FieldHistoryConfigController.ConfigWrapper fieldRow = new FieldHistoryConfigController.ConfigWrapper();
        fieldRow.objectApiName = 'Account';
        fieldRow.fieldApiName = 'Fax';
        fieldRow.active = false;
        fieldRow.isObjectSentinel = false;

        FieldHistoryConfigController.ConfigWrapper sentinel = new FieldHistoryConfigController.ConfigWrapper();
        sentinel.objectApiName = 'Account';
        sentinel.fieldApiName = FieldHistoryConfigProvider.OBJECT_SENTINEL_FIELD;
        sentinel.objectEnabled = true;
        sentinel.isObjectSentinel = true;

        try {
            FieldHistoryConfigController.saveConfigs(
                JSON.serialize(new List<FieldHistoryConfigController.ConfigWrapper>{ fieldRow, sentinel })
            );
            System.assert(false, 'An inactive field does not satisfy audit trail');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Account'), e.getMessage());
        }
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
    static void saveRejectsSystemDateFields() {
        FieldHistoryConfigController.ConfigWrapper w = new FieldHistoryConfigController.ConfigWrapper();
        w.objectApiName = 'Account';
        w.fieldApiName = 'CreatedById';
        w.trackOnUpdate = true;
        w.active = true;
        Boolean thrown = false;
        try {
            FieldHistoryConfigController.saveConfigs(
                JSON.serialize(new List<FieldHistoryConfigController.ConfigWrapper>{ w })
            );
        } catch (Exception e) {
            thrown = true;
        }
        System.assert(thrown, 'CreatedById cannot be saved for history');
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

        String sentinelDn = FieldHistoryConfigController.buildDeveloperName('Account', 'OBJECT');
        System.assertEquals('Account_OBJECT', sentinelDn, 'Sentinel developer name uses OBJECT suffix');
    }

    private class MetadataDeleteMock implements HttpCalloutMock {
        Boolean succeed;

        MetadataDeleteMock(Boolean succeed) {
            this.succeed = succeed;
        }

        public HttpResponse respond(HttpRequest request) {
            lastDeleteBody = request.getBody();
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setStatus('OK');
            String result = succeed
                ? '<success>true</success>'
                : '<success>false</success><message>Cannot delete</message>';
            response.setBody('<deleteMetadataResponse><result>' + result + '</result></deleteMetadataResponse>');
            return response;
        }
    }
}
