/**
 * futFieldScoring
 *
 * Admin UI for discovering, configuring, and scoring fields on a target object.
 *
 * Workflow:
 *  1. Admin picks an object (defaults to Opportunity).
 *  2. Component loads all fields via FieldConfigController.getFieldsForDiscovery().
 *  3. Admin can:
 *     - Check "Track" to start collecting telemetry for a field.
 *     - Check "Candidate Hide" to have the field masked in the pilot.
 *     - Click "Refresh Score" to re-run population + dependency checks.
 *     - Click "Score All" to run FieldScoringService for all tracked fields.
 *  4. Changes are saved individually via saveFieldConfig().
 *
 * Exposed on App Builder for the FUT Admin App.
 */
import { LightningElement, api, track } from 'lwc';
import getFieldsForDiscovery   from '@salesforce/apex/FieldConfigController.getFieldsForDiscovery';
import saveFieldConfig         from '@salesforce/apex/FieldConfigController.saveFieldConfig';
import runScoringForObject     from '@salesforce/apex/FieldConfigController.runScoringForObject';
import refreshPopulationScore  from '@salesforce/apex/FieldConfigController.refreshPopulationScore';
import enqueueDependencyRefresh from '@salesforce/apex/FieldConfigController.enqueueDependencyRefresh';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

const OBJECT_OPTIONS = [
    { label: 'Opportunity',  value: 'Opportunity' },
    { label: 'Account',      value: 'Account' },
    { label: 'Contact',      value: 'Contact' },
    { label: 'Lead',         value: 'Lead' },
    { label: 'Case',         value: 'Case' }
];

const COLUMNS = [
    { label: 'Field Label',     fieldName: 'fieldLabel',       type: 'text',    sortable: true },
    { label: 'API Name',        fieldName: 'fieldApiName',     type: 'text',    sortable: true },
    { label: 'Type',            fieldName: 'fieldType',        type: 'text',    sortable: true },
    { label: 'Custom',          fieldName: 'isCustom',         type: 'boolean', sortable: true },
    { label: 'Track?',          fieldName: 'isTracked',        type: 'boolean', sortable: true,
      editable: true },
    { label: 'Candidate Hide?', fieldName: 'isCandidateHide',  type: 'boolean', sortable: true,
      editable: true },
    { label: 'Population %',    fieldName: 'populationScore',  type: 'number',  sortable: true,
      cellAttributes: { alignment: 'right' } },
    { label: 'Deps',            fieldName: 'dependencyCount',  type: 'number',  sortable: true,
      cellAttributes: { alignment: 'right' } },
    { label: 'Hide Confidence', fieldName: 'hideConfidence',   type: 'number',  sortable: true,
      cellAttributes: { alignment: 'right' } },
    { label: 'Recommendation',  fieldName: 'recommendation',   type: 'text',    sortable: true },
    { label: 'Last Scored',     fieldName: 'lastScored',       type: 'date',    sortable: true,
      typeAttributes: { year: 'numeric', month: 'short', day: '2-digit',
                        hour: '2-digit', minute: '2-digit' } }
];

export default class FutFieldScoring extends LightningElement {

    @api objectApiName = 'Opportunity';

    @track isLoading        = true;
    @track isScoringAll     = false;
    @track error            = null;
    @track rows             = [];
    @track searchTerm       = '';
    @track showTrackedOnly  = false;
    @track selectedObject   = 'Opportunity';
    @track sortedBy         = 'fieldLabel';
    @track sortDirection    = 'asc';

    objectOptions = OBJECT_OPTIONS;
    columns       = COLUMNS;

    // -------------------------------------------------------------------------
    // Lifecycle
    // -------------------------------------------------------------------------

    connectedCallback() {
        this.selectedObject = this.objectApiName;
        this.loadRows();
    }

    // -------------------------------------------------------------------------
    // Data
    // -------------------------------------------------------------------------

    async loadRows() {
        this.isLoading = true;
        this.error     = null;
        try {
            const data = await getFieldsForDiscovery({ objectApiName: this.selectedObject });
            this.rows = data;
        } catch (err) {
            this.error = err.body ? err.body.message : String(err);
        } finally {
            this.isLoading = false;
        }
    }

    // -------------------------------------------------------------------------
    // Computed
    // -------------------------------------------------------------------------

    get filteredRows() {
        let data = this.rows || [];
        if (this.showTrackedOnly) data = data.filter(r => r.isTracked);
        if (this.searchTerm) {
            const term = this.searchTerm.toLowerCase();
            data = data.filter(r =>
                (r.fieldLabel  && r.fieldLabel.toLowerCase().includes(term)) ||
                (r.fieldApiName && r.fieldApiName.toLowerCase().includes(term))
            );
        }

        // Sort
        const dir = this.sortDirection === 'asc' ? 1 : -1;
        const key = this.sortedBy;
        return [...data].sort((a, b) => {
            const av = a[key] ?? '';
            const bv = b[key] ?? '';
            if (av < bv) return -dir;
            if (av > bv) return  dir;
            return 0;
        });
    }

    get trackedCount() {
        return (this.rows || []).filter(r => r.isTracked).length;
    }

    get candidateCount() {
        return (this.rows || []).filter(r => r.isCandidateHide).length;
    }

    get totalCount() {
        return (this.rows || []).length;
    }

    // -------------------------------------------------------------------------
    // Handlers — object / filter controls
    // -------------------------------------------------------------------------

    handleObjectChange(event) {
        this.selectedObject = event.detail.value;
        this.loadRows();
    }

    handleSearchChange(event) {
        this.searchTerm = event.target.value;
    }

    handleTrackedToggle(event) {
        this.showTrackedOnly = event.target.checked;
    }

    handleSort(event) {
        this.sortedBy      = event.detail.fieldName;
        this.sortDirection = event.detail.sortDirection;
    }

    // -------------------------------------------------------------------------
    // Handlers — cell save (inline edit for Track + Candidate Hide checkboxes)
    // -------------------------------------------------------------------------

    async handleSave(event) {
        const updatedFields = event.detail.draftValues;
        const errors = [];

        for (const draft of updatedFields) {
            // Find the original row
            const original = this.rows.find(r => r.fieldApiName === draft.fieldApiName);
            if (!original) continue;

            const isTracked       = draft.isTracked       !== undefined ? draft.isTracked       : original.isTracked;
            const isCandidateHide = draft.isCandidateHide !== undefined ? draft.isCandidateHide : original.isCandidateHide;

            try {
                const id = await saveFieldConfig({
                    objectApiName:  this.selectedObject,
                    fieldApiName:   original.fieldApiName,
                    fieldLabel:     original.fieldLabel,
                    fieldType:      original.fieldType,
                    isCandidateHide,
                    isActive:       isTracked
                });

                // Update local row state
                this.rows = this.rows.map(r => {
                    if (r.fieldApiName === original.fieldApiName) {
                        return {
                            ...r,
                            isTracked,
                            isCandidateHide,
                            fieldConfigId: id
                        };
                    }
                    return r;
                });
            } catch (err) {
                errors.push({
                    id: draft.fieldApiName,
                    errors: [{ message: err.body ? err.body.message : String(err) }]
                });
            }
        }

        if (errors.length) {
            this.dispatchEvent(new ShowToastEvent({
                title:   'Some saves failed',
                message: errors.map(e => e.errors[0].message).join('; '),
                variant: 'error'
            }));
        } else {
            this.dispatchEvent(new ShowToastEvent({
                title:   'Saved',
                message: 'Field configuration updated.',
                variant: 'success'
            }));
        }
    }

    handleCancel() {
        // No-op: datatable manages draft state internally
    }

    // -------------------------------------------------------------------------
    // Handlers — scoring
    // -------------------------------------------------------------------------

    async handleScoreAll() {
        this.isScoringAll = true;
        try {
            await runScoringForObject({ objectApiName: this.selectedObject });
            this.dispatchEvent(new ShowToastEvent({
                title:   'Scoring queued',
                message: 'Population scoring is running asynchronously. Refresh in a few moments.',
                variant: 'info'
            }));
        } catch (err) {
            this.dispatchEvent(new ShowToastEvent({
                title:   'Scoring failed',
                message: err.body ? err.body.message : String(err),
                variant: 'error'
            }));
        } finally {
            this.isScoringAll = false;
        }
    }

    async handleRefreshScore(event) {
        const { fieldConfigId, fieldApiName } = event.detail;
        if (!fieldConfigId) {
            this.dispatchEvent(new ShowToastEvent({
                title:   'Not tracked',
                message: 'Enable tracking for this field first before refreshing its score.',
                variant: 'warning'
            }));
            return;
        }
        try {
            // Refresh population score
            await refreshPopulationScore({ fieldConfigId });
            // Enqueue dependency refresh (callout — must be async)
            await enqueueDependencyRefresh({ fieldConfigId });
            this.dispatchEvent(new ShowToastEvent({
                title:   'Refresh queued',
                message: `Dependency check for ${fieldApiName} is running. Reload in a moment.`,
                variant: 'info'
            }));
            // Reload to pick up new scores
            await this.loadRows();
        } catch (err) {
            this.dispatchEvent(new ShowToastEvent({
                title:   'Refresh failed',
                message: err.body ? err.body.message : String(err),
                variant: 'error'
            }));
        }
    }

    handleRefresh() {
        this.loadRows();
    }
}
