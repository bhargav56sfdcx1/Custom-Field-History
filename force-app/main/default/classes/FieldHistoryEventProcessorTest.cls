@IsTest
private class FieldHistoryEventProcessorTest {
    private static String changesJson(List<FieldHistoryChange> changes) {
        return JSON.serialize(changes);
    }

    @IsTest
    static void fansOutOneRowPerFieldChange() {
        // Two events (two records) carrying 3 and 2 field changes -> 5 rows.
        Field_History_Event__e evtA = new Field_History_Event__e(
            Object_Name__c = 'Account',
            Record_Id__c = '001000000000AAA',
            Operation__c = 'Update',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = 'tx-1',
            Changes__c = changesJson(new List<FieldHistoryChange>{
                new FieldHistoryChange('Name', 'Old A', 'New A'),
                new FieldHistoryChange('Phone', '111', '222'),
                new FieldHistoryChange('Fax', '000', '999')
            })
        );
        Field_History_Event__e evtB = new Field_History_Event__e(
            Object_Name__c = 'Account',
            Record_Id__c = '001000000000BBB',
            Operation__c = 'Update',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = 'tx-1',
            Changes__c = changesJson(new List<FieldHistoryChange>{
                new FieldHistoryChange('Name', 'Old B', 'New B'),
                new FieldHistoryChange('Website', null, 'example.com')
            })
        );

        Test.startTest();
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{ evtA, evtB });
        Test.stopTest();

        List<Custom_Field_History__c> logs = [
            SELECT Field_Name__c, Old_Value__c, New_Value__c, Changed_By__c, Record_Id__c
            FROM Custom_Field_History__c
        ];
        System.assertEquals(5, logs.size(), 'One row per field change across all events');
        System.assertEquals(3, [SELECT COUNT() FROM Custom_Field_History__c WHERE Record_Id__c = '001000000000AAA']);
        System.assertEquals(2, [SELECT COUNT() FROM Custom_Field_History__c WHERE Record_Id__c = '001000000000BBB']);
        System.assertEquals(UserInfo.getUserId(), logs[0].Changed_By__c, 'Changed By resolved to a User');
    }

    @IsTest
    static void handlesInvalidUserBlankPayloadAndEmptyInput() {
        Test.startTest();
        FieldHistoryEventProcessor.process(null);
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>());
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{
            // Valid change but invalid user id.
            new Field_History_Event__e(
                Object_Name__c = 'Account',
                Record_Id__c = '001000000000CCC',
                Operation__c = 'Create',
                Changed_By__c = 'not-an-id',
                Change_Timestamp__c = System.now(),
                Changes__c = changesJson(new List<FieldHistoryChange>{
                    new FieldHistoryChange('Name', null, 'Acme')
                })
            ),
            // Blank payload -> contributes no rows.
            new Field_History_Event__e(
                Object_Name__c = 'Account',
                Record_Id__c = '001000000000DDD',
                Operation__c = 'Create',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = System.now(),
                Changes__c = ''
            )
        });
        Test.stopTest();

        List<Custom_Field_History__c> logs = [SELECT Changed_By__c FROM Custom_Field_History__c];
        System.assertEquals(1, logs.size(), 'Only the valid change produced a row');
        System.assertEquals(null, logs[0].Changed_By__c, 'Invalid user id is nulled out');
    }

    @IsTest
    static void platformEventTriggerPersistsRows() {
        Test.startTest();
        EventBus.publish(new Field_History_Event__e(
            Object_Name__c = 'Account',
            Record_Id__c = '001000000000AAA',
            Operation__c = 'Create',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = 'tx-9',
            Changes__c = changesJson(new List<FieldHistoryChange>{
                new FieldHistoryChange('Name', null, 'Acme'),
                new FieldHistoryChange('Phone', null, '111')
            })
        ));
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM Custom_Field_History__c], 'Trigger fanned the event into two rows');
    }
}
