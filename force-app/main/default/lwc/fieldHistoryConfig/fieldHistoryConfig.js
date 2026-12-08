import { LightningElement, track, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import LightningConfirm from 'lightning/confirm';
import getTrackableObjects from '@salesforce/apex/FieldHistoryConfigController.getTrackableObjects';
import getObjectFields from '@salesforce/apex/FieldHistoryConfigController.getObjectFields';
import getExistingConfigs from '@salesforce/apex/FieldHistoryConfigController.getExistingConfigs';
import saveConfigs from '@salesforce/apex/FieldHistoryConfigController.saveConfigs';
import deleteConfig from '@salesforce/apex/FieldHistoryConfigController.deleteConfig';

const OBJECT_SENTINEL_FIELD = '*';
const ARCHIVE_JOB_OBJECT = 'Archive_Job';

function withStatus(row) {
    const inactive = row.active === false || row.active === 'false';
    return { ...row, statusLabel: inactive ? 'Inactive' : 'Active' };
}

const COLUMNS = [
    { label: 'Object', fieldName: 'objectApiName', type: 'text', sortable: true },
    { label: 'Field', fieldName: 'fieldApiName', type: 'text', sortable: true },
    { label: 'Type', fieldName: 'fieldType', type: 'text', initialWidth: 120 },
    { label: 'Create', fieldName: 'trackOnCreate', type: 'boolean', initialWidth: 90 },
    { label: 'Update', fieldName: 'trackOnUpdate', type: 'boolean', initialWidth: 90 },
    { label: 'Delete', fieldName: 'trackOnDelete', type: 'boolean', initialWidth: 90 },
    { label: 'Undelete', fieldName: 'trackOnUndelete', type: 'boolean', initialWidth: 100 },
    { label: 'Status', fieldName: 'statusLabel', type: 'text', initialWidth: 110 },
    {
        type: 'button-icon',
        initialWidth: 50,
        typeAttributes: {
            iconName: 'utility:edit',
            name: 'edit',
            title: 'Edit',
            alternativeText: 'Edit',
            variant: 'bare'
        }
    },
    {
        type: 'button-icon',
        initialWidth: 50,
        typeAttributes: {
            iconName: 'utility:delete',
            name: 'delete',
            title: 'Delete',
            alternativeText: 'Delete',
            variant: 'bare'
        }
    }
];

export default class FieldHistoryConfig extends LightningElement {
    columns = COLUMNS;

    @track objectOptions = [];
    @track fieldOptions = [];
    @track standardHistoryFields = [];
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
    isEditOpen = false;
    isEditSaving = false;
    @track editDraft;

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
            ? 'Audit trail enabled'
            : 'Audit trail stopped — field history will not be captured';
    }

    get hasStandardHistoryFields() {
        return this.standardHistoryFields.length > 0;
    }

    get standardHistorySummary() {
        const names = this.standardHistoryFields.map((field) => field.label);
        if (names.length <= 8) {
            return names.join(', ');
        }
        return `${names.slice(0, 8).join(', ')}, and ${names.length - 8} more`;
    }

    get editTitle() {
        if (!this.editDraft) {
            return 'Edit field';
        }
        return `Edit ${this.editDraft.objectApiName}.${this.editDraft.fieldApiName}`;
    }

    get showFieldRequiredMessage() {
        return this.hasSelectedObject
            && this.objectEnabled
            && !this.objectHasActiveField(this.selectedObject);
    }

    // ----- Handlers ----------------------------------------------------
    async handleObjectChange(event) {
        this.selectedObject = event.detail.value;
        this.selectedField = '';
        this.fieldOptions = [];
        this.standardHistoryFields = [];
        this.syncObjectEnabledToggle();
        if (!this.selectedObject) {
            return;
        }
        this.isLoading = true;
        try {
            const fields = await getObjectFields({ objectApiName: this.selectedObject });
            this.fieldOptions = (fields || []).filter((field) => !field.standardHistory);
            this.standardHistoryFields = (fields || []).filter((field) => field.standardHistory);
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
        if (this.objectEnabled && !this.objectHasActiveField(this.selectedObject)) {
            this.showToast(
                'Select a field',
                `Audit trail is enabled for ${this.selectedObject}. Select at least one field before saving.`,
                'warning'
            );
        }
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
        const blocked = (this.standardHistoryFields || []).some((field) => field.value === this.selectedField);
        if (blocked) {
            this.showToast(
                'Already in Salesforce history',
                `${this.selectedObject}.${this.selectedField} is already tracked by Salesforce field history.`,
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
                `${this.selectedObject}.${this.selectedField} is already in the list. Use Edit on that row.`,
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
        this.configRows = [...this.configRows, withStatus(newRow)];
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

    handleRowAction(event) {
        const source = this.configRows.find((row) => row.id === event.detail.row.id) || event.detail.row;
        if (event.detail.action.name === 'delete') {
            this.deleteRow(source);
            return;
        }
        if (event.detail.action.name !== 'edit') {
            return;
        }
        this.editDraft = {
            id: source.id,
            objectApiName: source.objectApiName,
            fieldApiName: source.fieldApiName,
            fieldType: source.fieldType || '',
            trackOnCreate: source.trackOnCreate !== false,
            trackOnUpdate: source.trackOnUpdate !== false,
            trackOnDelete: source.trackOnDelete !== false,
            trackOnUndelete: source.trackOnUndelete !== false,
            active: source.active !== false
        };
        this.isEditOpen = true;
    }

    async deleteRow(row) {
        const confirmed = await LightningConfirm.open({
            message: `Delete ${row.objectApiName}.${row.fieldApiName} from the audit trail?`,
            label: 'Delete field',
            theme: 'warning'
        });
        if (!confirmed) {
            return;
        }
        if (!row.developerName) {
            this.configRows = this.configRows.filter((item) => item.id !== row.id);
            this.showToast('Field removed', `${row.objectApiName}.${row.fieldApiName} was removed.`, 'success');
            return;
        }
        this.isSaving = true;
        try {
            await deleteConfig({ developerName: row.developerName });
            this.configRows = this.configRows.filter((item) => item.id !== row.id);
            this.showToast('Field deleted', `${row.objectApiName}.${row.fieldApiName} was deleted.`, 'success');
        } catch (error) {
            this.showToast('Delete failed', this.reduceError(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    handleEditToggle(event) {
        const field = event.target.name;
        this.editDraft = { ...this.editDraft, [field]: event.target.checked };
    }

    handleEditCancel() {
        if (this.isEditSaving) {
            return;
        }
        this.isEditOpen = false;
        this.editDraft = undefined;
    }

    async handleEditSave() {
        if (!this.editDraft || this.isEditSaving) {
            return;
        }
        const previousRows = this.configRows;
        this.configRows = this.configRows.map((row) =>
            row.id === this.editDraft.id
                ? withStatus({
                      ...row,
                      trackOnCreate: this.editDraft.trackOnCreate,
                      trackOnUpdate: this.editDraft.trackOnUpdate,
                      trackOnDelete: this.editDraft.trackOnDelete,
                      trackOnUndelete: this.editDraft.trackOnUndelete,
                      active: this.editDraft.active
                  })
                : row
        );
        const merged = this.applyDrafts();
        const standardHistory = this.activeRowsAlreadyInStandardHistory(merged);
        if (standardHistory.length) {
            this.configRows = previousRows;
            this.showToast(
                'Already in Salesforce history',
                `Salesforce field history is already enabled for ${standardHistory.join(', ')}. Remove those fields from the custom audit trail.`,
                'warning'
            );
            return;
        }
        const missingFields = this.objectsMissingAnActiveField(merged);
        if (missingFields.length) {
            this.configRows = previousRows;
            this.showToast(
                'Select a field',
                `Audit trail is enabled for ${missingFields.join(', ')}. Keep at least one field active before saving.`,
                'warning'
            );
            return;
        }
        this.isEditSaving = true;
        try {
            await saveConfigs({ configsJson: JSON.stringify(merged) });
            this.showToast(
                'Field updated',
                `${this.editDraft.objectApiName}.${this.editDraft.fieldApiName} was saved.`,
                'success'
            );
            this.isEditOpen = false;
            this.editDraft = undefined;
        } catch (error) {
            this.configRows = previousRows;
            this.showToast('Save failed', this.reduceError(error), 'error');
        } finally {
            this.isEditSaving = false;
        }
    }

    async handleSave(event) {
        const eventDrafts = event?.detail?.draftValues;
        if (Array.isArray(eventDrafts) && eventDrafts.length) {
            const map = new Map(this.draftValues.map((d) => [d.id, d]));
            eventDrafts.forEach((c) => map.set(c.id, { ...map.get(c.id), ...c }));
            this.draftValues = Array.from(map.values());
        }
        const merged = this.applyDrafts();
        const standardHistory = this.activeRowsAlreadyInStandardHistory(merged);
        if (standardHistory.length) {
            this.showToast(
                'Already in Salesforce history',
                `Salesforce field history is already enabled for ${standardHistory.join(', ')}. Remove those fields from the custom audit trail.`,
                'warning'
            );
            return;
        }
        const missingFields = this.objectsMissingAnActiveField(merged);
        if (missingFields.length) {
            this.showToast(
                'Select a field',
                `Audit trail is enabled for ${missingFields.join(', ')}. Select at least one field before saving.`,
                'warning'
            );
            return;
        }
        this.isSaving = true;
        try {
            await saveConfigs({ configsJson: JSON.stringify(merged) });
            this.showToast(
                'Configuration submitted',
                'Changes will be saved after deployment.',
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
            if (row.objectApiName === ARCHIVE_JOB_OBJECT) {
                return;
            }
            if (row.isObjectSentinel || row.fieldApiName === OBJECT_SENTINEL_FIELD) {
                enablement[row.objectApiName] = {
                    developerName: row.developerName,
                    masterLabel: row.masterLabel,
                    objectApiName: row.objectApiName,
                    objectEnabled: row.objectEnabled !== false,
                    archiveEnabled: row.archiveEnabled === true
                };
            } else {
                fieldRows.push(withStatus({ ...row, id: row.developerName }));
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
                archiveEnabled: entry.archiveEnabled === true,
                isObjectSentinel: true
            });
        });

        return [...fieldPayload, ...sentinelPayload];
    }

    activeRowsAlreadyInStandardHistory(rows) {
        const blocked = new Set(
            (this.standardHistoryFields || []).map((field) => `${this.selectedObject}.${field.value}`)
        );
        return (rows || [])
            .filter((row) => {
                if (!row.objectApiName || row.fieldApiName === OBJECT_SENTINEL_FIELD || row.isObjectSentinel) {
                    return false;
                }
                if (row.active === false || row.active === 'false') {
                    return false;
                }
                return blocked.has(`${row.objectApiName}.${row.fieldApiName}`);
            })
            .map((row) => `${row.objectApiName}.${row.fieldApiName}`);
    }

    objectHasActiveField(objectApiName) {
        const draftMap = new Map(this.draftValues.map((d) => [d.id, d]));
        return this.configRows.some((row) => {
            if (row.objectApiName !== objectApiName) {
                return false;
            }
            const draft = draftMap.get(row.id);
            const active = draft && draft.active !== undefined ? draft.active : row.active;
            return active !== false && active !== 'false';
        });
    }

    objectsMissingAnActiveField(rows) {
        const enabled = new Map();
        const activeCount = new Map();
        (rows || []).forEach((row) => {
            if (!row.objectApiName || row.objectApiName === ARCHIVE_JOB_OBJECT) {
                return;
            }
            const key = row.objectApiName.toLowerCase();
            const sentinel = row.isObjectSentinel || row.fieldApiName === OBJECT_SENTINEL_FIELD;
            if (sentinel) {
                if (row.objectEnabled !== false) {
                    enabled.set(key, row.objectApiName);
                }
            } else if (row.active !== false && row.active !== 'false') {
                activeCount.set(key, (activeCount.get(key) || 0) + 1);
            }
        });
        return Array.from(enabled.entries())
            .filter(([key]) => !activeCount.get(key))
            .map(([, name]) => name);
    }

    resetAddForm() {
        this.selectedField = '';
        this.newTrackCreate = true;
        this.newTrackUpdate = true;
        this.newTrackDelete = true;
        this.newTrackUndelete = true;
    }

    showToast(title, message, variant, mode) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode }));
    }

    reduceError(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Unknown error';
    }
}
