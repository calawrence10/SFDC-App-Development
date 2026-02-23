/**
 * futAdminDashboard
 *
 * Admin analytics dashboard for Field Usage Telemetry.
 *
 * Surfaces:
 *  - Pilot summary KPIs (total users, reveals, fields tracked, safe-to-hide count)
 *  - Per-field interaction table with sortable columns
 *  - Recommendation badges: Safe to Hide / Review Needed / Keep / Insufficient Data
 *  - Date range filter (last 7 / 30 / 90 days / all time)
 *  - Object switcher (defaults to Opportunity)
 *
 * Exposed on App Builder for the FUT Admin App home page.
 */
import { LightningElement, api, track } from 'lwc';
import getFieldStats   from '@salesforce/apex/TelemetryController.getFieldStats';
import getPilotSummary from '@salesforce/apex/TelemetryController.getPilotSummary';

const DATE_RANGE_OPTIONS = [
    { label: 'Last 7 days',  value: '7' },
    { label: 'Last 30 days', value: '30' },
    { label: 'Last 90 days', value: '90' },
    { label: 'All time',     value: '0' }
];

const COLUMNS = [
    { label: 'Field Label',         fieldName: 'fieldLabel',      type: 'text',    sortable: true },
    { label: 'API Name',            fieldName: 'fieldApiName',    type: 'text',    sortable: true },
    { label: 'Population %',        fieldName: 'populationScore', type: 'number',  sortable: true,
      cellAttributes: { alignment: 'right' } },
    { label: 'Reveals',             fieldName: 'totalReveals',    type: 'number',  sortable: true,
      cellAttributes: { alignment: 'right' } },
    { label: 'Unique Revealers',    fieldName: 'uniqueRevealers', type: 'number',  sortable: true,
      cellAttributes: { alignment: 'right' } },
    { label: 'Hide Confidence',     fieldName: 'hideConfidence',  type: 'number',  sortable: true,
      cellAttributes: { alignment: 'right' } },
    { label: 'Recommendation',      fieldName: 'recommendation',  type: 'text',    sortable: true },
    { label: 'Last Revealed',       fieldName: 'lastRevealed',    type: 'date',    sortable: true,
      typeAttributes: { year: 'numeric', month: 'short', day: '2-digit' } }
];

export default class FutAdminDashboard extends LightningElement {

    @api objectApiName = 'Opportunity';

    @track isLoading    = true;
    @track error        = null;
    @track fieldStats   = [];
    @track summary      = {};
    @track daysBack     = '30';
    @track sortedBy     = 'totalReveals';
    @track sortDirection = 'desc';

    dateRangeOptions = DATE_RANGE_OPTIONS;
    columns          = COLUMNS;

    // -------------------------------------------------------------------------
    // Lifecycle
    // -------------------------------------------------------------------------

    connectedCallback() {
        this.loadData();
    }

    // -------------------------------------------------------------------------
    // Data loading
    // -------------------------------------------------------------------------

    async loadData() {
        this.isLoading = true;
        this.error     = null;
        try {
            const [stats, summary] = await Promise.all([
                getFieldStats({
                    objectApiName: this.objectApiName,
                    daysBack: parseInt(this.daysBack, 10)
                }),
                getPilotSummary({ objectApiName: this.objectApiName })
            ]);
            this.fieldStats = stats;
            this.summary    = summary || {};
        } catch (err) {
            this.error = err.body ? err.body.message : String(err);
        } finally {
            this.isLoading = false;
        }
    }

    // -------------------------------------------------------------------------
    // Computed summary KPI getters
    // -------------------------------------------------------------------------

    get totalPilotUsers()  { return this.summary.totalPilotUsers  || 0; }
    get totalInteractions(){ return this.summary.totalInteractions || 0; }
    get totalReveals()     { return this.summary.totalReveals      || 0; }
    get fieldsTracked()    { return this.summary.fieldsTracked     || 0; }
    get fieldsSafeToHide() { return this.summary.fieldsSafeToHide || 0; }

    get pilotStartLabel() {
        return this.summary.pilotStartDate
            ? new Date(this.summary.pilotStartDate).toLocaleDateString()
            : '—';
    }
    get pilotEndLabel() {
        return this.summary.pilotEndDate
            ? new Date(this.summary.pilotEndDate).toLocaleDateString()
            : 'Ongoing';
    }

    get hasStats() {
        return this.fieldStats && this.fieldStats.length > 0;
    }

    get sortedStats() {
        const data = [...(this.fieldStats || [])];
        const dir  = this.sortDirection === 'asc' ? 1 : -1;
        const key  = this.sortedBy;
        data.sort((a, b) => {
            const av = a[key] ?? (typeof a[key] === 'number' ? 0 : '');
            const bv = b[key] ?? (typeof b[key] === 'number' ? 0 : '');
            if (av < bv) return -dir;
            if (av > bv) return  dir;
            return 0;
        });
        return data;
    }

    // -------------------------------------------------------------------------
    // Handlers
    // -------------------------------------------------------------------------

    handleDateRangeChange(event) {
        this.daysBack = event.detail.value;
        this.loadData();
    }

    handleSort(event) {
        this.sortedBy      = event.detail.fieldName;
        this.sortDirection = event.detail.sortDirection;
    }

    handleRefresh() {
        this.loadData();
    }

    // -------------------------------------------------------------------------
    // Recommendation row styling helper (used in template)
    // -------------------------------------------------------------------------

    get statsWithBadgeClass() {
        return (this.sortedStats || []).map(s => ({
            ...s,
            badgeClass: this.getBadgeClass(s.recommendation)
        }));
    }

    getBadgeClass(recommendation) {
        switch (recommendation) {
            case 'Safe to Hide':      return 'slds-badge slds-badge_success';
            case 'Review Needed':     return 'slds-badge slds-badge_warning';
            case 'Keep':              return 'slds-badge slds-badge_error';
            default:                  return 'slds-badge slds-badge_lightest';
        }
    }
}
