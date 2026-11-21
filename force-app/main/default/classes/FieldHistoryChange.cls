/**
 * Serializable DTO representing a single field change on a record.
 *
 * Nested under FieldHistoryRecordChange in the Changes__c JSON payload of a
 * single Field_History_Event__e that covers the whole trigger batch. The short
 * property names keep the JSON payload compact.
 */
public class FieldHistoryChange {
    public String f;   // field API name
    public String o;   // old value
    public String n;   // new value
    public String t;   // source field display type (STRING, CURRENCY, REFERENCE, ...)

    public FieldHistoryChange() {}

    public FieldHistoryChange(String fieldApiName, String oldValue, String newValue) {
        this(fieldApiName, oldValue, newValue, null);
    }

    public FieldHistoryChange(String fieldApiName, String oldValue, String newValue, String fieldType) {
        this.f = fieldApiName;
        this.o = oldValue;
        this.n = newValue;
        this.t = fieldType;
    }
}
