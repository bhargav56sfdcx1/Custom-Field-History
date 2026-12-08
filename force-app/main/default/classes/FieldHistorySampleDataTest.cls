@IsTest
private class FieldHistorySampleDataTest {

    @IsTest
    static void eachRunCreatesThreeAccountsWithFiveContacts() {
        FieldHistorySampleData.Result first = FieldHistorySampleData.generate();
        FieldHistorySampleData.Result second = FieldHistorySampleData.generate();

        System.assertEquals(3, first.accountIds.size(), first.report);
        System.assertEquals(15, first.contactIds.size(), first.report);
        System.assertEquals(3, first.createdAccountNames.size(), first.report);
        System.assertNotEquals(first.createdAccountNames[0], second.createdAccountNames[0], first.report);
        System.assert(first.createdAccountNames[1].contains(' of '), first.createdAccountNames[1]);
        System.assert(first.createdAccountNames[2].contains(' & '), first.createdAccountNames[2]);
        System.assert(first.report.contains(first.runLabel), first.report);

        Map<Id, Account> accounts = new Map<Id, Account>([
            SELECT Name, (SELECT FirstName, LastName FROM Contacts)
            FROM Account
            WHERE Id IN :first.accountIds
        ]);
        System.assertEquals(3, accounts.size());
        for (Account account : accounts.values()) {
            System.assertEquals(5, account.Contacts.size(), account.Name);
            System.assert(account.Name.contains(first.runLabel), account.Name);
            for (Contact contact : account.Contacts) {
                System.assert(!contact.FirstName.contains(first.runLabel), contact.FirstName);
                System.assert(contact.LastName.contains(first.runLabel), contact.LastName);
            }
        }

        Set<String> accountFields = FieldHistoryConfigProvider.getObjectConfig('Account') == null
            ? new Set<String>()
            : FieldHistoryConfigProvider.getObjectConfig('Account').updateFields;
        if (containsField(accountFields, 'Name')) {
            for (Account account : accounts.values()) {
                System.assert(account.Name.startsWith('Revised '), account.Name);
            }
        }
    }

    private static Boolean containsField(Set<String> fields, String apiName) {
        if (fields == null) {
            return false;
        }
        for (String fieldName : fields) {
            if (fieldName != null && fieldName.equalsIgnoreCase(apiName)) {
                return true;
            }
        }
        return false;
    }
}
