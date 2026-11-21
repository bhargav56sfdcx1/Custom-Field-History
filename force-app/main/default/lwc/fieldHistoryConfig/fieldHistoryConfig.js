import { LightningElement, track, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import getTrackableObjects from '@salesforce/apex/FieldHistoryConfigController.getTrackableObjects';
import getObjectFields from '@salesforce/apex/FieldHistoryConfigController.getObjectFields';
import getExistingConfigs from '@salesforce/apex/FieldHistoryConfigController.getExistingConfigs';
import saveConfigs from '@salesforce/apex/FieldHistoryConfigController.saveConfigs';

const OBJECT_SENTINEL_FIELD = '*';

const COLUMNS = [
    { label: 'Object', fieldName: 'objectApiName', type: 'text', sortable: true },
    { label: 'Field', fieldName: 'fieldApiName', type: 'text', sortable: true },
    { label: 'Type', fieldName: 'fieldType', type: 'text', initialWidth: 120 },
    { label: 'Create', fieldName: 'trackOnCreate', type: 'boolean', editable: true, initialWidth: 90 },
    { label: 'Update', fieldName: 'trackOnUpdate', type: 'boolean', editable: true, initialWidth: 90 },
    { label: 'Delete', fieldName: 'trackOnDelete', type: 'boolean', editable: true, initialWidth: 90 },
    { label: 'Undelete', fieldName: 'trackOnUndelete', type: 'boolean', editable: true, initialWidth: 100 },
    { label: 'Active', fieldName: 'active', type: 'boolean', editable: true, initialWidth: 90 },
    {
        type: 'action',
        typeAttributes: {
            rowActions: [
                { label: 'Deactivate', name: 'deactivate' },
                { label: 'Activate', name: 'activate' }
            ]
        }
    }
];

export default class FieldHistoryConfig extends LightningElement {
    columns = COLUMNS;

    @track objectOptions = [];
    @track fieldOptions = [];
    @track configRows = [];
    /** Map of objectApiName -> { developerName, objectEnabled } for sentinel rows. */
    @track objectEnablement = {};

    selectedObject = '';
    selectedField = '';
    objectEnabled = true;
    newTrackCreate = true;
    newTrackUpdate = true;
    newTrackDelete = true;
    newTrackUndelete = true;

    draftValues = [];
    isLoading = false;
    isSaving = false;

    wiredConfigResult;

    // ----- Wires -------------------------------------------------------
    @wire(getTrackableObjects)
    wiredObjects({ data, error }) {
        if (data) {
            this.objectOptions = data;
        } else if (error) {
            this.showToast('Error loading objects', this.reduceError(error), 'error');
        }
    }

    @wire(getExistingConfigs)
    wiredConfigs(result) {
        this.wiredConfigResult = result;
        if (result.data) {
            this.applyLoadedConfigs(result.data);
        } else if (result.error) {
            this.showToast('Error loading configuration', this.reduceError(result.error), 'error');
        }
    }

    // ----- Getters -----------------------------------------------------
    get hasRows() {
        return this.configRows && this.configRows.length > 0;
    }

    get isAddDisabled() {
        return !this.selectedObject || !this.selectedField;
    }

    get fieldSelectDisabled() {
        return !this.selectedObject || this.fieldOptions.length === 0;
    }

    get hasSelectedObject() {
        return !!this.selectedObject;
    }

    get objectTrackingLabel() {
        return this.objectEnabled
            ? 'Object tracking enabled'
            : 'Object tracking stopped — field history will not be captured';
    }

    // ----- Handlers ----------------------------------------------------
    async handleObjectChange(event) {
        this.selectedObject = event.detail.value;
        this.selectedField = '';
        this.fieldOptions = [];
        this.syncObjectEnabledToggle();
        if (!this.selectedObject) {
            return;
        }
        this.isLoading = true;
        try {
            const fields = await getObjectFields({ objectApiName: this.selectedObject });
            this.fieldOptions = fields;
        } catch (error) {
            this.showToast('Error loading fields', this.reduceError(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    handleFieldChange(event) {
        this.selectedField = event.detail.value;
    }

    handleObjectEnabledToggle(event) {
        this.objectEnabled = event.target.checked;
        if (!this.selectedObject) {
            return;
        }
        const current = this.objectEnablement[this.selectedObject] || {};
        this.objectEnablement = {
            ...this.objectEnablement,
            [this.selectedObject]: {
                ...current,
                objectApiName: this.selectedObject,
                objectEnabled: this.objectEnabled
            }
        };
    }

    handleCreateToggle(event) {
        this.newTrackCreate = event.target.checked;
    }
    handleUpdateToggle(event) {
        this.newTrackUpdate = event.target.checked;
    }
    handleDeleteToggle(event) {
        this.newTrackDelete = event.target.checked;
    }
    handleUndeleteToggle(event) {
        this.newTrackUndelete = event.target.checked;
    }

    handleAddRow() {
        if (this.isAddDisabled) {
            return;
        }
        if (this.selectedField === OBJECT_SENTINEL_FIELD) {
            this.showToast(
                'Reserved field',
                '"*" is reserved for the object-level enablement row.',
                'warning'
            );
            return;
        }
        const exists = this.configRows.some(
            (r) =>
                r.objectApiName === this.selectedObject &&
                r.fieldApiName === this.selectedField
        );
        if (exists) {
            this.showToast(
                'Already added',
                `${this.selectedObject}.${this.selectedField} is already in the list. Edit it inline instead.`,
                'warning'
            );
            return;
        }
        const selected = (this.fieldOptions || []).find((f) => f.value === this.selectedField);
        const newRow = {
            id: `${this.selectedObject}_${this.selectedField}_new`,
            developerName: '',
            masterLabel: `${this.selectedObject} ${this.selectedField}`,
            objectApiName: this.selectedObject,
            fieldApiName: this.selectedField,
            fieldType: selected ? selected.type : null,
            trackOnCreate: this.newTrackCreate,
            trackOnUpdate: this.newTrackUpdate,
            trackOnDelete: this.newTrackDelete,
            trackOnUndelete: this.newTrackUndelete,
            active: true,
            objectEnabled: true,
            isObjectSentinel: false
        };
        this.configRows = [...this.configRows, newRow];
        // Ensure a sentinel entry exists for this object so save persists the kill switch.
        if (!this.objectEnablement[this.selectedObject]) {
            this.objectEnablement = {
                ...this.objectEnablement,
                [this.selectedObject]: {
                    objectApiName: this.selectedObject,
                    objectEnabled: this.objectEnabled
                }
            };
        }
        this.resetAddForm();
    }

    handleCellChange(event) {
        const changes = event.detail.draftValues;
        const map = new Map(this.draftValues.map((d) => [d.id, d]));
        changes.forEach((c) => {
            map.set(c.id, { ...map.get(c.id), ...c });
        });
        this.draftValues = Array.from(map.values());
    }

    handleRowAction(event) {
        const actionName = event.detail.action.name;
        const row = event.detail.row;
        const active = actionName === 'activate';
        this.configRows = this.configRows.map((r) =>
            r.id === row.id ? { ...r, active } : r
        );
    }

    async handleSave(event) {
        const eventDrafts = event?.detail?.draftValues;
        if (Array.isArray(eventDrafts) && eventDrafts.length) {
            const map = new Map(this.draftValues.map((d) => [d.id, d]));
            eventDrafts.forEach((c) => map.set(c.id, { ...map.get(c.id), ...c }));
            this.draftValues = Array.from(map.values());
        }
        const merged = this.applyDrafts();
        this.isSaving = true;
        try {
            await saveConfigs({ configsJson: JSON.stringify(merged) });
            this.showToast(
                'Configuration submitted',
                'Your field history configuration is being deployed. It may take up to a minute to take effect.',
                'success'
            );
            this.draftValues = [];
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            setTimeout(() => refreshApex(this.wiredConfigResult), 4000);
        } catch (error) {
            this.showToast('Save failed', this.reduceError(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    handleRefresh() {
        refreshApex(this.wiredConfigResult);
    }

    // ----- Helpers -----------------------------------------------------
    applyLoadedConfigs(rows) {
        const enablement = {};
        const fieldRows = [];
        rows.forEach((row) => {
            if (row.isObjectSentinel || row.fieldApiName === OBJECT_SENTINEL_FIELD) {
                enablement[row.objectApiName] = {
                    developerName: row.developerName,
                    masterLabel: row.masterLabel,
                    objectApiName: row.objectApiName,
                    objectEnabled: row.objectEnabled !== false
                };
            } else {
                fieldRows.push({ ...row, id: row.developerName });
            }
        });
        this.objectEnablement = enablement;
        this.configRows = fieldRows;
        this.syncObjectEnabledToggle();
    }

    syncObjectEnabledToggle() {
        if (!this.selectedObject) {
            this.objectEnabled = true;
            return;
        }
        const entry = this.objectEnablement[this.selectedObject];
        this.objectEnabled = entry ? entry.objectEnabled !== false : true;
    }

    applyDrafts() {
        const draftMap = new Map(this.draftValues.map((d) => [d.id, d]));
        const fieldPayload = this.configRows.map((row) => {
            const draft = draftMap.get(row.id);
            const merged = draft ? { ...row, ...draft } : { ...row };
            return {
                developerName: merged.developerName,
                masterLabel: merged.masterLabel,
                objectApiName: merged.objectApiName,
                fieldApiName: merged.fieldApiName,
                fieldType: merged.fieldType,
                trackOnCreate: merged.trackOnCreate,
                trackOnUpdate: merged.trackOnUpdate,
                trackOnDelete: merged.trackOnDelete,
                trackOnUndelete: merged.trackOnUndelete,
                active: merged.active,
                objectEnabled: true,
                isObjectSentinel: false
            };
        });

        // Always persist sentinel rows for objects that have field configs or an explicit toggle.
        const objects = new Set([
            ...fieldPayload.map((r) => r.objectApiName),
            ...Object.keys(this.objectEnablement)
        ]);
        if (this.selectedObject) {
            objects.add(this.selectedObject);
        }

        const sentinelPayload = [];
        objects.forEach((objectApiName) => {
            if (!objectApiName) {
                return;
            }
            const entry = this.objectEnablement[objectApiName] || {};
            const enabled =
                objectApiName === this.selectedObject
                    ? this.objectEnabled
                    : entry.objectEnabled !== false;
            sentinelPayload.push({
                developerName: entry.developerName || '',
                masterLabel: entry.masterLabel || `${objectApiName} Object`,
                objectApiName,
                fieldApiName: OBJECT_SENTINEL_FIELD,
                trackOnCreate: false,
                trackOnUpdate: false,
                trackOnDelete: false,
                trackOnUndelete: false,
                active: true,
                objectEnabled: enabled,
                isObjectSentinel: true
            });
        });

        return [...fieldPayload, ...sentinelPayload];
    }

    resetAddForm() {
        this.selectedField = '';
        this.newTrackCreate = true;
        this.newTrackUpdate = true;
        this.newTrackDelete = true;
        this.newTrackUndelete = true;
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    reduceError(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Unknown error';
    }
}
