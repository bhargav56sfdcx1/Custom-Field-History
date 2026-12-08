@IsTest
private class FieldHistoryArchiveControllerTest {

    private static void useAccountConfig(Boolean jobEnabled, Boolean accountArchived) {
        FieldHistoryArchiveController.configOverride = new List<Field_History_Config__mdt>{
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Name',
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = '*',
                Object_Enabled__c = true,
                Archive_Enabled__c = accountArchived,
                Active__c = true
            ),
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Archive_Job',
                Field_API_Name__c = '*',
                Object_Enabled__c = jobEnabled,
                Retention_Days__c = 90,
                Active__c = true
            )
        };
    }

    @IsTest
    static void missingRetentionDefaultsToSevenDays() {
        FieldHistoryArchiveController.configOverride = new List<Field_History_Config__mdt>{
            new Field_History_Config__mdt(
                Object_API_Name__c = 'Account',
                Field_API_Name__c = 'Name',
                Active__c = true
            )
        };

        FieldHistoryArchiveController.ArchiveSetup setup = FieldHistoryArchiveController.getSetup();

        System.assertEquals(
            7,
            setup.retentionDays,
            'A job with no saved retention uses 7 days'
        );
    }

    @IsTest
    static void setupShowsJobObjectsAndNoSchedule() {
        useAccountConfig(true, true);

        FieldHistoryArchiveController.ArchiveSetup setup = FieldHistoryArchiveController.getSetup();

        System.assertEquals(true, setup.jobEnabled, 'Job record is on');
        System.assertEquals(90, setup.retentionDays, 'Retention comes from the job record');
        System.assertEquals(null, setup.schedule, 'Nothing is scheduled yet');
        System.assertEquals(1, setup.objects.size(), 'Account is the only configured object');
        System.assertEquals('Account', setup.objects[0].objectApiName);
        System.assertEquals(true, setup.objects[0].archiveEnabled);
    }

    @IsTest
    static void saveRejectsBadRetentionAndUnknownObjects() {
        useAccountConfig(true, false);

        try {
            FieldHistoryArchiveController.saveSetup(true, 0, new List<String>{ 'Account' });
            System.assert(false, 'Zero retention should be rejected');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Retention days'), e.getMessage());
        }

        try {
            FieldHistoryArchiveController.saveSetup(true, 90, new List<String>{ 'Contact' });
            System.assert(false, 'An unconfigured object should be rejected');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Contact'), e.getMessage());
        }

        try {
            FieldHistoryArchiveController.saveSetup(true, 90, new List<String>{ '' });
            System.assert(false, 'A blank object name should be rejected');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('required'), e.getMessage());
        }
    }

    @IsTest
    static void saveAcceptsAConfiguredObject() {
        useAccountConfig(true, false);

        Test.startTest();
        Id deployId = FieldHistoryArchiveController.saveSetup(true, 30, new List<String>{ 'Account' });
        Test.stopTest();

        System.assertEquals(null, deployId, 'Metadata deploy is skipped in tests');
    }

    @IsTest
    static void startRequiresAnEnabledJobAndAnObject() {
        useAccountConfig(false, true);
        try {
            FieldHistoryArchiveController.startSchedule();
            System.assert(false, 'A stopped job should not be scheduled');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Turn the archive job on'), e.getMessage());
        }

        useAccountConfig(true, false);
        try {
            FieldHistoryArchiveController.startSchedule();
            System.assert(false, 'A job with no archive objects should not start');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('at least one object'), e.getMessage());
        }
    }

    @IsTest
    static void startAndStopUseTheSystemSchedule() {
        useAccountConfig(true, true);

        FieldHistoryArchiveController.startSchedule();
        FieldHistoryArchiveController.ArchiveSetup running = FieldHistoryArchiveController.getSetup();
        System.assertNotEquals(null, running.schedule, 'CronTrigger should show the nightly job');
        System.assertEquals('WAITING', running.schedule.state);
        System.assertNotEquals(null, running.schedule.nextFireTime, 'Next run comes from CronTrigger');

        try {
            FieldHistoryArchiveController.startSchedule();
            System.assert(false, 'A second start should be rejected');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('already scheduled'), e.getMessage());
        }

        FieldHistoryArchiveController.stopSchedule();
        System.assertEquals(
            0,
            [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :FieldHistoryArchiveController.SCHEDULE_NAME],
            'Stop removes the scheduled job'
        );
    }

    @IsTest
    static void historyComesFromAsyncApexJob() {
        useAccountConfig(true, false);

        Test.startTest();
        Database.executeBatch(new FieldHistoryArchiveBatch(), 200);
        Test.stopTest();

        FieldHistoryArchiveController.ArchiveSetup setup = FieldHistoryArchiveController.getSetup();
        System.assert(setup.runs.size() > 0, 'The batch should appear in Apex job history');
        System.assertEquals('Completed', setup.runs[0].status);
    }
}
