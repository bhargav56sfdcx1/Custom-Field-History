import { LightningElement, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getSetup from '@salesforce/apex/FieldHistoryArchiveController.getSetup';
import saveSetup from '@salesforce/apex/FieldHistoryArchiveController.saveSetup';
import startSchedule from '@salesforce/apex/FieldHistoryArchiveController.startSchedule';
import stopSchedule from '@salesforce/apex/FieldHistoryArchiveController.stopSchedule';

const OBJECT_COLUMNS = [
    { label: 'Object', fieldName: 'objectApiName', type: 'text' },
    {
        label: 'Available for archive',
        fieldName: 'archiveEnabled',
        type: 'boolean',
        editable: true
    }
];

const RUN_COLUMNS = [
    {
        label: 'Submitted',
        fieldName: 'createdDate',
        type: 'date',
        typeAttributes: {
            year: 'numeric',
            month: 'short',
            day: '2-digit',
            hour: '2-digit',
            minute: '2-digit'
        }
    },
    { label: 'Status', fieldName: 'status', type: 'text' },
    { label: 'Batches processed', fieldName: 'batchesProcessed', type: 'number' },
    { label: 'Total batches', fieldName: 'totalBatches', type: 'number' },
    { label: 'Errors', fieldName: 'errors', type: 'number' },
    {
        label: 'Completed',
        fieldName: 'completedDate',
        type: 'date',
        typeAttributes: {
            year: 'numeric',
            month: 'short',
            day: '2-digit',
            hour: '2-digit',
            minute: '2-digit'
        }
    },
    { label: 'Message', fieldName: 'message', type: 'text' }
];

export default class FieldHistoryArchiveConfig extends LightningElement {
    objectColumns = OBJECT_COLUMNS;
    runColumns = RUN_COLUMNS;

    @track objects = [];
    @track runs = [];
    schedule;
    jobEnabled = false;
    retentionDays = 7;
    draftValues = [];

    isLoading = true;
    isSaving = false;
    isWorking = false;

    connectedCallback() {
        this.load();
    }

    get hasObjects() {
        return this.objects.length > 0;
    }

    get hasRuns() {
        return this.runs.length > 0;
    }

    get hasSchedule() {
        return !!this.schedule;
    }

    get startDisabled() {
        return this.isWorking || this.isSaving || !this.jobEnabled || !!this.schedule || this.draftValues.length > 0;
    }

    async load() {
        this.isLoading = true;
        try {
            const setup = await getSetup();
            this.applySetup(setup);
        } catch (error) {
            this.toast('Could not load archive settings', this.message(error), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    applySetup(setup) {
        this.jobEnabled = setup.jobEnabled === true;
        this.retentionDays = setup.retentionDays == null ? 7 : setup.retentionDays;
        this.schedule = setup.schedule;
        this.objects = (setup.objects || []).map((row) => ({
            objectApiName: row.objectApiName,
            archiveEnabled: row.archiveEnabled === true
        }));
        this.runs = setup.runs || [];
        this.draftValues = [];
    }

    handleJobToggle(event) {
        this.jobEnabled = event.target.checked;
    }

    handleRetentionChange(event) {
        const raw = event.detail.value;
        this.retentionDays = raw === '' || raw === null || raw === undefined ? null : Number(raw);
    }

    handleCellChange(event) {
        const changes = event.detail.draftValues;
        const map = new Map(this.draftValues.map((row) => [row.objectApiName, row]));
        changes.forEach((change) => {
            map.set(change.objectApiName, { ...map.get(change.objectApiName), ...change });
        });
        this.draftValues = Array.from(map.values());
    }

    selectedObjects() {
        const drafts = new Map(this.draftValues.map((row) => [row.objectApiName, row]));
        return this.objects
            .map((row) => ({ ...row, ...drafts.get(row.objectApiName) }))
            .filter((row) => row.archiveEnabled === true)
            .map((row) => row.objectApiName);
    }

    async handleSave() {
        if (!this.retentionIsValid()) {
            this.toast(
                'Check retention days',
                'Enter a whole number from 1 to 3650. Only history older than that many days is archived.',
                'warning'
            );
            return;
        }
        this.isSaving = true;
        try {
            await saveSetup({
                jobEnabled: this.jobEnabled,
                retentionDays: this.retentionDays,
                archiveObjectNames: this.selectedObjects()
            });
            this.toast(
                'Archive settings submitted',
                this.jobEnabled
                    ? 'The archive configuration is being deployed. Save finishes before you start the nightly job.'
                    : 'The archive job is off and the schedule has been stopped.',
                'success'
            );
            this.draftValues = [];
        } catch (error) {
            this.toast('Save failed', this.message(error), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    async handleStart() {
        if (this.draftValues.length > 0 || !this.jobEnabled) {
            this.toast('Save first', 'Save the archive settings before starting the nightly job.', 'warning');
            return;
        }
        this.isWorking = true;
        try {
            await startSchedule();
            this.toast('Archive job scheduled', 'The batch runs nightly at 02:00.', 'success');
            await this.load();
        } catch (error) {
            this.toast('Could not start the job', this.message(error), 'error');
        } finally {
            this.isWorking = false;
        }
    }

    async handleStop() {
        this.isWorking = true;
        try {
            await stopSchedule();
            await saveSetup({
                jobEnabled: false,
                retentionDays: this.retentionDays,
                archiveObjectNames: this.selectedObjects()
            });
            this.jobEnabled = false;
            this.toast('Archive job stopped', 'The schedule is cleared and the job switch is off.', 'success');
            await this.load();
        } catch (error) {
            this.toast('Could not stop the job', this.message(error), 'error');
        } finally {
            this.isWorking = false;
        }
    }

    handleRefresh() {
        this.load();
    }

    retentionIsValid() {
        const days = Number(this.retentionDays);
        return Number.isInteger(days) && days >= 1 && days <= 3650;
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    message(error) {
        if (Array.isArray(error?.body)) {
            return error.body.map((item) => item.message).join(', ');
        }
        return error?.body?.message || error?.message || 'Unknown error';
    }
}
