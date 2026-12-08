/**
 * Creates a fresh, readable Account and Contact set and then edits every
 * audited field configured in Field_History_Config__mdt.
 *
 * Each run inserts 3 Accounts and 5 Contacts on each Account. Names are new
 * every run. The three Accounts use different name shapes so the batch is
 * easy to spot in the UI:
 *   Blue Harbor Market · 28 Nov 23:57:04 · 1
 *   Studio of Cedar Ridge · 28 Nov 23:57:04 · 1
 *   Maple Street & Silver Finch · 28 Nov 23:57:04 · 1
 *
 * Audited fields are read from metadata at runtime, so a new config row is
 * picked up without changing this class. Fields tracked on update are edited.
 * When an object has no update fields, every active configured field is edited.
 *
 * Usage:
 *   FieldHistorySampleData.Result data = FieldHistorySampleData.generate();
 *   System.debug(data.report);
 */
public with sharing class FieldHistorySampleData {

    public static final Integer ACCOUNT_COUNT = 3;
    public static final Integer CONTACTS_PER_ACCOUNT = 5;

    private static final List<String> PLACES = new List<String>{
        'Blue Harbor', 'Cedar Ridge', 'Maple Street', 'Silver Finch', 'Red Lantern',
        'Gold Meadow', 'Quiet Pier', 'Bright Orchard', 'Copper Lane', 'Willow Gate'
    };
    private static final List<String> TRADES = new List<String>{
        'Market', 'Supply', 'Studio', 'Goods', 'Works', 'Press', 'Foundry', 'Atelier'
    };
    private static final List<String> FIRST_NAMES = new List<String>{
        'Priya', 'Owen', 'Mina', 'Leo', 'Sara', 'Jonah', 'Adele', 'Noah', 'Ruth', 'Ivan'
    };
    private static final List<String> LAST_NAMES = new List<String>{
        'Shah', 'Blake', 'Okoye', 'Marin', 'Nguyen', 'Patel', 'Ibarra', 'Cho', 'Adler', 'Berg'
    };

    private static Integer runSequence = 0;

    public class Result {
        public String runLabel;
        public List<Id> accountIds = new List<Id>();
        public List<Id> contactIds = new List<Id>();
        public List<String> createdAccountNames = new List<String>();
        public String report;
    }

    /** Inserts a new set, edits the audited fields, and returns the readable report. */
    public static Result generate() {
        runSequence++;
        String runLabel = Datetime.now().format('d MMM HH:mm:ss') + ' · ' + runSequence;
        Integer offset = (Integer) Math.mod(Datetime.now().getTime(), (Long) PLACES.size());

        List<Account> accounts = new List<Account>();
        List<String> patterns = new List<String>();
        for (Integer slot = 0; slot < ACCOUNT_COUNT; slot++) {
            accounts.add(new Account(Name = accountName(slot, offset, runLabel)));
            patterns.add(patternLabel(slot));
        }
        insert accounts;

        List<Contact> contacts = new List<Contact>();
        for (Integer slot = 0; slot < accounts.size(); slot++) {
            for (Integer n = 0; n < CONTACTS_PER_ACCOUNT; n++) {
                Integer person = (slot * CONTACTS_PER_ACCOUNT) + n + 1;
                String given = FIRST_NAMES[n];
                String family = LAST_NAMES[n];
                contacts.add(new Contact(
                    AccountId = accounts[slot].Id,
                    FirstName = given,
                    LastName = family + ' ' + person + ' · ' + runLabel,
                    Email = emailFor(given, family, slot, n, runSequence)
                ));
            }
        }
        insert contacts;

        EditResult accountEdits = editAuditedFields(accounts, 'Account');
        EditResult contactEdits = editAuditedFields(contacts, 'Contact');
        List<String> lines = new List<String>();
        lines.add('Audit sample ' + runLabel);
        lines.add('');
        lines.addAll(accountEdits.summary);
        lines.addAll(contactEdits.summary);

        Map<Id, Account> accountsById = new Map<Id, Account>(accounts);
        Map<Id, List<Contact>> contactsByAccount = new Map<Id, List<Contact>>();
        for (Contact contact : contacts) {
            if (!contactsByAccount.containsKey(contact.AccountId)) {
                contactsByAccount.put(contact.AccountId, new List<Contact>());
            }
            contactsByAccount.get(contact.AccountId).add(contact);
        }

        Result result = new Result();
        result.runLabel = runLabel;
        for (Integer slot = 0; slot < accounts.size(); slot++) {
            Account account = accountsById.get(accounts[slot].Id);
            result.accountIds.add(account.Id);
            result.createdAccountNames.add(accountName(slot, offset, runLabel));
            lines.add('');
            lines.add(
                'Account ' + (slot + 1) + ' (' + patterns[slot] + '): ' +
                result.createdAccountNames[slot] + ' [' + account.Id + ']'
            );
            lines.addAll(prefixed('  ', accountEdits.changes.get(account.Id)));
            List<Contact> family = contactsByAccount.get(account.Id);
            if (family == null) {
                continue;
            }
            for (Contact contact : family) {
                result.contactIds.add(contact.Id);
                lines.add(
                    '  Contact: ' + contact.FirstName + ' ' + contact.LastName +
                    ' [' + contact.Id + ']'
                );
                lines.addAll(prefixed('    ', contactEdits.changes.get(contact.Id)));
            }
        }
        result.report = String.join(lines, '\n');
        System.debug(LoggingLevel.INFO, result.report);
        return result;
    }

    private static String patternLabel(Integer slot) {
        if (slot == 0) {
            return 'place + trade';
        }
        if (slot == 1) {
            return 'trade of place';
        }
        return 'place & place';
    }

    private static String accountName(Integer slot, Integer offset, String runLabel) {
        Integer placeAt = Math.mod(offset + slot, PLACES.size());
        Integer otherPlace = Math.mod(placeAt + 3, PLACES.size());
        Integer tradeAt = Math.mod(offset + slot, TRADES.size());
        String place = PLACES[placeAt];
        String trade = TRADES[tradeAt];
        String body;
        if (slot == 0) {
            body = place + ' ' + trade;
        } else if (slot == 1) {
            body = trade + ' of ' + place;
        } else {
            body = place + ' & ' + PLACES[otherPlace];
        }
        return body + ' · ' + runLabel;
    }

    private static String emailFor(
        String firstName,
        String lastName,
        Integer accountSlot,
        Integer contactSlot,
        Integer sequence
    ) {
        String local = (firstName + '.' + lastName + '.' + accountSlot + contactSlot + '.' + sequence)
            .toLowerCase()
            .replace(' ', '');
        return local + '@audit.example';
    }

    private class EditResult {
        List<String> summary = new List<String>();
        Map<Id, List<String>> changes = new Map<Id, List<String>>();
    }

    /**
     * Writes a new value into each audited field that can be updated.
     * The summary names the configured fields. changes holds one before/after
     * line per record so the report can show what was generated.
     */
    private static EditResult editAuditedFields(List<SObject> records, String objectApiName) {
        EditResult result = new EditResult();
        Set<String> fieldNames = auditedFieldNames(objectApiName);
        if (fieldNames.isEmpty()) {
            result.summary.add(objectApiName + ' audited fields: none');
            return result;
        }
        result.summary.add(objectApiName + ' audited fields: ' + String.join(sorted(fieldNames), ', '));

        Map<String, Schema.SObjectField> fieldMap =
            records[0].getSObjectType().getDescribe().fields.getMap();
        List<String> skipped = new List<String>();
        Set<String> alreadySkipped = new Set<String>();
        List<Schema.DescribeFieldResult> editable = new List<Schema.DescribeFieldResult>();
        for (String fieldName : sorted(fieldNames)) {
            Schema.SObjectField field = fieldMap.get(fieldName);
            if (field == null) {
                skipped.add(fieldName + ' (not on ' + objectApiName + ')');
                continue;
            }
            Schema.DescribeFieldResult describe = field.getDescribe();
            if (!canEdit(describe)) {
                skipped.add(describe.getName() + ' (not editable)');
                continue;
            }
            editable.add(describe);
        }

        Integer salt = 0;
        for (SObject record : records) {
            List<String> notes = new List<String>();
            for (Schema.DescribeFieldResult describe : editable) {
                Object before = record.get(describe.getName());
                Object next = revisedValue(before, describe, salt);
                if (next == null) {
                    if (alreadySkipped.add(describe.getName())) {
                        skipped.add(describe.getName() + ' (no alternate value)');
                    }
                    continue;
                }
                record.put(describe.getName(), next);
                notes.add(describe.getName() + ': ' + display(before) + ' -> ' + display(next));
            }
            result.changes.put(record.Id, notes);
            salt++;
        }
        if (!editable.isEmpty()) {
            update records;
        }
        if (!skipped.isEmpty()) {
            result.summary.add(objectApiName + ' skipped: ' + String.join(skipped, ', '));
        }
        return result;
    }

    private static List<String> prefixed(String prefix, List<String> lines) {
        List<String> padded = new List<String>();
        if (lines == null) {
            return padded;
        }
        for (String line : lines) {
            padded.add(prefix + line);
        }
        return padded;
    }

    private static String display(Object value) {
        return value == null || String.valueOf(value) == '' ? '(blank)' : String.valueOf(value);
    }

    /** Update-tracked fields when any exist; otherwise every active configured field. */
    private static Set<String> auditedFieldNames(String objectApiName) {
        FieldHistoryConfigProvider.ObjectHistoryConfig cfg =
            FieldHistoryConfigProvider.getObjectConfig(objectApiName);
        if (cfg == null) {
            return new Set<String>();
        }
        if (cfg.updateFields != null && !cfg.updateFields.isEmpty()) {
            return cfg.updateFields;
        }
        return cfg.allFields == null ? new Set<String>() : cfg.allFields;
    }

    private static Boolean canEdit(Schema.DescribeFieldResult describe) {
        if (describe == null || !describe.isUpdateable() || describe.isCalculated() || describe.isAutoNumber()) {
            return false;
        }
        Schema.DisplayType type = describe.getType();
        return type != Schema.DisplayType.REFERENCE
            && type != Schema.DisplayType.ID
            && type != Schema.DisplayType.BASE64
            && type != Schema.DisplayType.ADDRESS
            && type != Schema.DisplayType.LOCATION
            && type != Schema.DisplayType.ENCRYPTEDSTRING
            && describe.getController() == null;
    }

    private static Object revisedValue(Object current, Schema.DescribeFieldResult describe, Integer salt) {
        switch on describe.getType() {
            when STRING, TEXTAREA {
                return revisedText(current, describe, salt);
            }
            when PHONE {
                String next = '(415) 555-' + padded(1000 + Math.mod(salt, 8000));
                return next == stringOf(current) ? '(628) 555-0199' : next;
            }
            when EMAIL {
                String next = 'revised.' + salt + '@audit.example';
                return next == stringOf(current) ? 'edited.' + salt + '@audit.example' : next;
            }
            when URL {
                return 'https://audit.example/run/' + salt;
            }
            when BOOLEAN {
                return current == true ? false : true;
            }
            when DATE {
                Date next = Date.today().addDays(1 + salt);
                return next == current ? next.addDays(1) : next;
            }
            when DATETIME {
                Datetime next = System.now().addDays(1).addMinutes(salt);
                return next == current ? next.addMinutes(1) : next;
            }
            when INTEGER {
                Integer start = current == null ? 0 : Integer.valueOf(String.valueOf(current));
                return start + 1 + salt;
            }
            when DOUBLE, CURRENCY, PERCENT {
                Decimal start = current == null ? 0 : Decimal.valueOf(String.valueOf(current));
                return start + 1 + salt;
            }
            when PICKLIST {
                return alternatePicklist(describe, stringOf(current), false);
            }
            when MULTIPICKLIST {
                return alternatePicklist(describe, stringOf(current), true);
            }
            when else {
                return null;
            }
        }
    }

    private static String revisedText(Object current, Schema.DescribeFieldResult describe, Integer salt) {
        String currentText = stringOf(current);
        String next = String.isBlank(currentText)
            ? 'Revised ' + describe.getLabel() + ' ' + (salt + 1)
            : 'Revised ' + currentText;
        Integer maxLen = describe.getLength();
        if (maxLen > 0 && next.length() > maxLen) {
            next = next.substring(0, maxLen);
        }
        if (next == stringOf(current)) {
            String edited = 'Edited ' + next;
            next = (maxLen > 0 && edited.length() > maxLen) ? edited.substring(0, maxLen) : edited;
        }
        return String.isBlank(next) ? null : next;
    }

    private static String alternatePicklist(
        Schema.DescribeFieldResult describe,
        String current,
        Boolean multi
    ) {
        List<String> choices = new List<String>();
        for (Schema.PicklistEntry entry : describe.getPicklistValues()) {
            if (!entry.isActive() || String.isBlank(entry.getValue())) {
                continue;
            }
            if (entry.getValue() == current) {
                continue;
            }
            choices.add(entry.getValue());
            if (!multi) {
                return entry.getValue();
            }
            if (choices.size() == 2) {
                break;
            }
        }
        return choices.isEmpty() ? null : String.join(choices, ';');
    }

    private static String padded(Integer value) {
        String text = String.valueOf(value);
        return text.length() > 4 ? text.substring(text.length() - 4) : text.leftPad(4, '0');
    }

    private static String stringOf(Object value) {
        return value == null ? null : String.valueOf(value);
    }

    private static List<String> sorted(Set<String> values) {
        List<String> names = new List<String>(values);
        names.sort();
        return names;
    }
}
