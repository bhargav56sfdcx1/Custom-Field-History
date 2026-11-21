/**
 * Serializable DTO representing a single field change on a record.
 *
 * A list of these is serialized into the Changes__c payload of one
 * Field_History_Event__e per record, and deserialized by
 * FieldHistoryEventProcessor to fan out into Custom_Field_History__c rows.
 * The short property names keep the JSON payload compact.
 */
public class FieldHistoryChange {
    public String f;   // field API name
    public String o;   // old value
    public String n;   // new value

    public FieldHistoryChange() {}

    public FieldHistoryChange(String fieldApiName, String oldValue, String newValue) {
        this.f = fieldApiName;
        this.o = oldValue;
        this.n = newValue;
    }
}
