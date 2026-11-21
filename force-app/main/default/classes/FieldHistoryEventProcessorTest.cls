@IsTest
private class FieldHistoryEventProcessorTest {
    private static FieldHistoryRecordChange rec(Id recordId, List<FieldHistoryChange> changes) {
        return new FieldHistoryRecordChange(recordId, changes);
    }

    private static String payload(List<FieldHistoryRecordChange> records) {
        return JSON.serialize(records);
    }

    @IsTest
    static void fansOutAcrossRecordsAndFields() {
        // ONE event covering two records carrying 3 and 2 field changes -> 5 rows.
        Field_History_Event__e evt = new Field_History_Event__e(
            Object_Name__c = 'Account',
            Operation__c = 'Update',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = 'tx-1',
            Changes__c = payload(new List<FieldHistoryRecordChange>{
                rec('001000000000AAA', new List<FieldHistoryChange>{
                    new FieldHistoryChange('Name', 'Old A', 'New A'),
                    new FieldHistoryChange('Phone', '111', '222'),
                    new FieldHistoryChange('Fax', '000', '999')
                }),
                rec('001000000000BBB', new List<FieldHistoryChange>{
                    new FieldHistoryChange('Name', 'Old B', 'New B'),
                    new FieldHistoryChange('Website', null, 'example.com')
                })
            })
        );

        Test.startTest();
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{ evt });
        Test.stopTest();

        Id accountA = '001000000000AAA';
        Id accountB = '001000000000BBB';
        System.assertEquals(5, [SELECT COUNT() FROM Custom_Field_History__c], 'One row per field change across all records');
        System.assertEquals(3, [SELECT COUNT() FROM Custom_Field_History__c WHERE Record_Id__c = :String.valueOf(accountA)]);
        System.assertEquals(2, [SELECT COUNT() FROM Custom_Field_History__c WHERE Record_Id__c = :String.valueOf(accountB)]);
        System.assertEquals(
            UserInfo.getUserId(),
            [SELECT Changed_By__c FROM Custom_Field_History__c LIMIT 1].Changed_By__c,
            'Changed By resolved to a User'
        );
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
                Operation__c = 'Create',
                Changed_By__c = 'not-an-id',
                Change_Timestamp__c = System.now(),
                Changes__c = payload(new List<FieldHistoryRecordChange>{
                    rec('001000000000CCC', new List<FieldHistoryChange>{
                        new FieldHistoryChange('Name', null, 'Acme')
                    })
                })
            ),
            // Blank payload -> contributes no rows.
            new Field_History_Event__e(
                Object_Name__c = 'Account',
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
            Operation__c = 'Create',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = 'tx-9',
            Changes__c = payload(new List<FieldHistoryRecordChange>{
                rec('001000000000AAA', new List<FieldHistoryChange>{
                    new FieldHistoryChange('Name', null, 'Acme'),
                    new FieldHistoryChange('Phone', null, '111')
                })
            })
        ));
        Test.stopTest();

        List<Custom_Field_History__c> rows = [SELECT Event_Uuid__c FROM Custom_Field_History__c];
        System.assertEquals(2, rows.size(), 'Trigger fanned the event into two rows');
        System.assert(String.isNotBlank(rows[0].Event_Uuid__c), 'Delivered event carries an EventUuid');
        System.assertEquals(rows[0].Event_Uuid__c, rows[1].Event_Uuid__c, 'Both rows come from the same event');
        System.assertEquals(1, [SELECT COUNT() FROM Field_History_Event_Receipt__c], 'One receipt per delivered event');
    }

    @IsTest
    static void repeatedEventUuidIsSkipped() {
        Field_History_Event__e evt = deliveredEvent('tx-dup');
        System.assert(String.isNotBlank(evt.EventUuid), 'loadDefaults populates EventUuid');

        Test.startTest();
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{ evt, evt });
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{ evt });
        Test.stopTest();

        List<Custom_Field_History__c> rows = [SELECT Event_Uuid__c, Field_Name__c FROM Custom_Field_History__c];
        System.assertEquals(1, rows.size(), 'Same EventUuid in this batch and a later batch inserts one row');
        System.assertEquals(evt.EventUuid, rows[0].Event_Uuid__c, 'History row stores the event id');
        System.assertEquals(1, [SELECT COUNT() FROM Field_History_Event_Receipt__c], 'One receipt for the repeated id');
    }

    @IsTest
    static void distinctEventUuidsBothInsert() {
        Field_History_Event__e first = deliveredEvent('tx-a');
        Field_History_Event__e second = deliveredEvent('tx-b');

        Test.startTest();
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{ first, second });
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM Custom_Field_History__c], 'Each EventUuid is its own change');
        System.assertEquals(2, [SELECT COUNT() FROM Field_History_Event_Receipt__c], 'Each EventUuid gets a receipt');
    }

    @IsTest
    static void blankEventUuidIsNotDeduped() {
        Field_History_Event__e evt = new Field_History_Event__e(
            Object_Name__c = 'Account',
            Operation__c = 'Update',
            Changed_By__c = UserInfo.getUserId(),
            Change_Timestamp__c = System.now(),
            Transaction_Id__c = 'tx-blank',
            Changes__c = payload(new List<FieldHistoryRecordChange>{
                rec('001000000000AAA', new List<FieldHistoryChange>{
                    new FieldHistoryChange('Name', 'Old', 'New')
                })
            })
        );

        Test.startTest();
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{ evt, evt });
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM Custom_Field_History__c], 'Without an EventUuid each delivery is inserted');
        System.assertEquals(0, [SELECT COUNT() FROM Field_History_Event_Receipt__c], 'No receipt when the event has no id');
    }

    private static Field_History_Event__e deliveredEvent(String transactionId) {
        Field_History_Event__e evt = (Field_History_Event__e) Field_History_Event__e.SObjectType.newSObject(null, true);
        evt.Object_Name__c = 'Account';
        evt.Operation__c = 'Update';
        evt.Changed_By__c = UserInfo.getUserId();
        evt.Change_Timestamp__c = System.now();
        evt.Transaction_Id__c = transactionId;
        evt.Changes__c = payload(new List<FieldHistoryRecordChange>{
            rec('001000000000AAA', new List<FieldHistoryChange>{
                new FieldHistoryChange('Name', 'Old', 'New')
            })
        });
        return evt;
    }

    @IsTest
    static void malformedPayloadIsLogged() {
        Test.startTest();
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{
            new Field_History_Event__e(
                Object_Name__c = 'Account',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = System.now(),
                Transaction_Id__c = 'tx-bad',
                Changes__c = 'this-is-not-json'
            )
        });
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Custom_Field_History__c], 'Nothing persisted from a bad payload');
        List<Field_History_Log__c> logs = [
            SELECT Status_Code__c, Transaction_Id__c, Changes__c
            FROM Field_History_Log__c
        ];
        System.assertEquals(1, logs.size(), 'Parse failure should produce one log row');
        System.assertEquals('PARSE_ERROR', logs[0].Status_Code__c, 'Status code marks a parse error');
        System.assertEquals('tx-bad', logs[0].Transaction_Id__c, 'Transaction id is preserved');
        System.assertEquals('this-is-not-json', logs[0].Changes__c, 'Raw payload preserved for inspection');
    }

    @IsTest
    static void insertFailureIsLogged() {
        // Record_Id__c is Text(18); an oversized id forces a STRING_TOO_LONG DML error.
        String oversizedId = '001000000000AAA_TOO_LONG_1234567890';
        String badRowPayload = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{
                'r' => oversizedId,
                'c' => new List<Map<String, Object>>{
                    new Map<String, Object>{ 'f' => 'Name', 'o' => 'Old', 'n' => 'New' }
                }
            }
        });

        Test.startTest();
        FieldHistoryEventProcessor.process(new List<Field_History_Event__e>{
            new Field_History_Event__e(
                Object_Name__c = 'Account',
                Operation__c = 'Update',
                Changed_By__c = UserInfo.getUserId(),
                Change_Timestamp__c = System.now(),
                Transaction_Id__c = 'tx-fail',
                Changes__c = badRowPayload
            )
        });
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Custom_Field_History__c], 'The oversized row should fail to insert');
        List<Field_History_Log__c> logs = [
            SELECT Message__c, Status_Code__c, Object_Name__c, Transaction_Id__c, Changes__c
            FROM Field_History_Log__c
        ];
        System.assertEquals(1, logs.size(), 'Insert failure should produce one log row');
        System.assertEquals('Account', logs[0].Object_Name__c, 'Object captured');
        System.assertEquals('tx-fail', logs[0].Transaction_Id__c, 'Transaction id captured');
        System.assert(
            logs[0].Message__c != null && logs[0].Message__c.contains('Name'),
            'Message should identify the failed field'
        );
        System.assert(
            logs[0].Changes__c != null && logs[0].Changes__c.contains('Name'),
            'Failed row payload preserved for replay'
        );
    }
}
