/**
 * Routes one field change into the typed old/new columns on
 * Custom_Field_History__c, and copies those columns onto the Big Object archive.
 *
 * The source display type (STRING, CURRENCY, REFERENCE, ...) is stored on the
 * row. Callers and reports read that value instead of describing the field.
 * Values that do not match their type, and text longer than 255 characters,
 * fall back to the text or long-text pair so the change is still kept.
 */
public with sharing class FieldHistoryValueMapper {

    public static final Integer TEXT_LIMIT = 255;

    public static void apply(Custom_Field_History__c row, String fieldType, String oldRaw, String newRaw) {
        row.Field_Type__c = fit(fieldType, 40);
        String type = normalize(fieldType);
        Boolean stored;
        if (type == 'CURRENCY') {
            stored = applyCurrency(row, oldRaw, newRaw);
        } else if (type == 'DOUBLE' || type == 'INTEGER' || type == 'LONG' || type == 'PERCENT') {
            stored = applyNumber(row, oldRaw, newRaw);
        } else if (type == 'DATE') {
            stored = applyDate(row, oldRaw, newRaw);
        } else if (type == 'DATETIME') {
            stored = applyDateTime(row, oldRaw, newRaw);
        } else if (type == 'BOOLEAN') {
            stored = applyBoolean(row, oldRaw, newRaw);
        } else if (type == 'REFERENCE' || type == 'ID') {
            stored = applyReference(row, oldRaw, newRaw);
        } else if (type == 'PICKLIST' || type == 'MULTIPICKLIST') {
            applyLimitedText(row, oldRaw, newRaw, true);
            stored = true;
        } else {
            applyLimitedText(row, oldRaw, newRaw, false);
            stored = true;
        }
        if (!stored) {
            applyLimitedText(row, oldRaw, newRaw, false);
        }
    }

    private static Boolean applyCurrency(Custom_Field_History__c row, String oldRaw, String newRaw) {
        try {
            row.Old_Currency_Value__c = toDecimal(oldRaw);
            row.New_Currency_Value__c = toDecimal(newRaw);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static Boolean applyNumber(Custom_Field_History__c row, String oldRaw, String newRaw) {
        try {
            row.Old_Number_Value__c = toDecimal(oldRaw);
            row.New_Number_Value__c = toDecimal(newRaw);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static Boolean applyDate(Custom_Field_History__c row, String oldRaw, String newRaw) {
        try {
            row.Old_Date_Value__c = toDate(oldRaw);
            row.New_Date_Value__c = toDate(newRaw);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static Boolean applyDateTime(Custom_Field_History__c row, String oldRaw, String newRaw) {
        try {
            row.Old_DateTime_Value__c = toDateTimeValue(oldRaw);
            row.New_DateTime_Value__c = toDateTimeValue(newRaw);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static Boolean applyBoolean(Custom_Field_History__c row, String oldRaw, String newRaw) {
        try {
            if (oldRaw != null) {
                row.Old_Boolean_Value__c = Boolean.valueOf(oldRaw);
            }
            if (newRaw != null) {
                row.New_Boolean_Value__c = Boolean.valueOf(newRaw);
            }
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    private static Boolean applyReference(Custom_Field_History__c row, String oldRaw, String newRaw) {
        if (exceeds(oldRaw, 18) || exceeds(newRaw, 18)) {
            return false;
        }
        row.Old_Reference_Value__c = oldRaw;
        row.New_Reference_Value__c = newRaw;
        return true;
    }

    private static void applyLimitedText(Custom_Field_History__c row, String oldRaw, String newRaw, Boolean picklist) {
        Boolean longValue = exceeds(oldRaw, TEXT_LIMIT) || exceeds(newRaw, TEXT_LIMIT);
        if (longValue) {
            row.Old_Long_Text_Value__c = oldRaw;
            row.New_Long_Text_Value__c = newRaw;
        } else if (picklist) {
            row.Old_Picklist_Value__c = oldRaw;
            row.New_Picklist_Value__c = newRaw;
        } else {
            row.Old_Text_Value__c = oldRaw;
            row.New_Text_Value__c = newRaw;
        }
    }

    private static Decimal toDecimal(String raw) {
        return String.isBlank(raw) ? null : Decimal.valueOf(raw);
    }

    private static Date toDate(String raw) {
        return String.isBlank(raw) ? null : Date.valueOf(raw);
    }

    private static Datetime toDateTimeValue(String raw) {
        return String.isBlank(raw) ? null : Datetime.valueOf(raw);
    }

    /** Single display string for the old side. Checkbox defaults are hidden on create/undelete. */
    public static String displayOld(Custom_Field_History__c row) {
        return displaySide(
            row,
            row.Old_Long_Text_Value__c,
            row.Old_Text_Value__c,
            row.Old_Picklist_Value__c,
            row.Old_Reference_Value__c,
            row.Old_Currency_Value__c,
            row.Old_Number_Value__c,
            row.Old_Date_Value__c,
            row.Old_DateTime_Value__c,
            row.Old_Boolean_Value__c,
            row.Operation__c == 'Create' || row.Operation__c == 'Undelete'
        );
    }

    /** Single display string for the new side. Checkbox defaults are hidden on delete. */
    public static String displayNew(Custom_Field_History__c row) {
        return displaySide(
            row,
            row.New_Long_Text_Value__c,
            row.New_Text_Value__c,
            row.New_Picklist_Value__c,
            row.New_Reference_Value__c,
            row.New_Currency_Value__c,
            row.New_Number_Value__c,
            row.New_Date_Value__c,
            row.New_DateTime_Value__c,
            row.New_Boolean_Value__c,
            row.Operation__c == 'Delete'
        );
    }

    private static String displaySide(
        Custom_Field_History__c row,
        String longText,
        String text,
        String picklist,
        String reference,
        Decimal currencyValue,
        Decimal numberValue,
        Date dateValue,
        Datetime dateTimeValue,
        Boolean booleanValue,
        Boolean hideBoolean
    ) {
        if (String.isNotBlank(longText)) {
            return longText;
        }
        if (String.isNotBlank(text)) {
            return text;
        }
        if (String.isNotBlank(picklist)) {
            return picklist;
        }
        if (String.isNotBlank(reference)) {
            return reference;
        }
        if (currencyValue != null) {
            return String.valueOf(currencyValue);
        }
        if (numberValue != null) {
            return String.valueOf(numberValue);
        }
        if (dateValue != null) {
            return String.valueOf(dateValue);
        }
        if (dateTimeValue != null) {
            return String.valueOf(dateTimeValue);
        }
        if (!hideBoolean && normalize(row.Field_Type__c) == 'BOOLEAN') {
            return String.valueOf(booleanValue);
        }
        return null;
    }

    /**
     * Copies the typed columns onto the archive. Checkbox, Date, and Currency
     * are stored in the closest Big Object types (text, date/time, number).
     */
    public static void copyToArchive(Custom_Field_History__c src, Custom_Field_History_Archive__b dest) {
        dest.Field_Type__c = src.Field_Type__c;
        dest.Old_Text_Value__c = src.Old_Text_Value__c;
        dest.New_Text_Value__c = src.New_Text_Value__c;
        dest.Old_Long_Text_Value__c = src.Old_Long_Text_Value__c;
        dest.New_Long_Text_Value__c = src.New_Long_Text_Value__c;
        dest.Old_Number_Value__c = src.Old_Number_Value__c;
        dest.New_Number_Value__c = src.New_Number_Value__c;
        dest.Old_Currency_Value__c = src.Old_Currency_Value__c;
        dest.New_Currency_Value__c = src.New_Currency_Value__c;
        dest.Old_Picklist_Value__c = src.Old_Picklist_Value__c;
        dest.New_Picklist_Value__c = src.New_Picklist_Value__c;
        dest.Old_Date_Value__c = dateForArchive(src.Old_Date_Value__c);
        dest.New_Date_Value__c = dateForArchive(src.New_Date_Value__c);
        dest.Old_DateTime_Value__c = src.Old_DateTime_Value__c;
        dest.New_DateTime_Value__c = src.New_DateTime_Value__c;
        dest.Old_Reference_Value__c = src.Old_Reference_Value__c;
        dest.New_Reference_Value__c = src.New_Reference_Value__c;
        dest.Old_Boolean_Value__c = booleanForArchive(
            src, src.Old_Boolean_Value__c, src.Operation__c == 'Create' || src.Operation__c == 'Undelete'
        );
        dest.New_Boolean_Value__c = booleanForArchive(
            src, src.New_Boolean_Value__c, src.Operation__c == 'Delete'
        );
    }

    /** Big Object has no Date type, so a date is stored as midnight date/time. */
    public static Datetime dateForArchive(Date value) {
        return toDateTime(value);
    }

    /**
     * Big Object has no Checkbox type. The true/false text is kept for a real
     * checkbox change and left blank when that side has no user-entered value.
     */
    public static String booleanForArchive(Custom_Field_History__c src, Boolean value, Boolean hidden) {
        return booleanText(src, value, hidden);
    }

    private static Datetime toDateTime(Date value) {
        return value == null ? null : Datetime.newInstance(value, Time.newInstance(0, 0, 0, 0));
    }

    private static String booleanText(Custom_Field_History__c src, Boolean value, Boolean hidden) {
        if (hidden || normalize(src.Field_Type__c) != 'BOOLEAN') {
            return null;
        }
        return String.valueOf(value);
    }

    private static String normalize(String fieldType) {
        return String.isBlank(fieldType) ? '' : fieldType.trim().toUpperCase();
    }

    private static String fit(String value, Integer maxLen) {
        if (String.isBlank(value)) {
            return null;
        }
        String trimmed = value.trim();
        return trimmed.length() > maxLen ? trimmed.substring(0, maxLen) : trimmed;
    }
    private static Boolean exceeds(String value, Integer maxLen) {
        return value != null && value.length() > maxLen;
    }

}
