/**
 * FieldConfigController
 *
 * @AuraEnabled controller backing the futFieldScoring admin component.
 *
 * Provides:
 *  - Discovery: enumerate all fields on an object and cross-reference with
 *    existing FUT_Field_Config__c records.
 *  - CRUD for FUT_Field_Config__c (mark as candidate, activate tracking).
 *  - Trigger scoring (async) for a single field or all fields on an object.
 *  - Dependency refresh for a single field (kicks off callout via Queueable).
 */
public with sharing class FieldConfigController {

    // -------------------------------------------------------------------------
    // Discovery
    // -------------------------------------------------------------------------

    public class FieldDiscoveryRow {
        @AuraEnabled public String  fieldApiName;
        @AuraEnabled public String  fieldLabel;
        @AuraEnabled public String  fieldType;
        @AuraEnabled public Boolean isCustom;
        @AuraEnabled public Boolean isTracked;          // has FUT_Field_Config__c
        @AuraEnabled public Boolean isCandidateHide;
        @AuraEnabled public String  fieldConfigId;      // null if not yet tracked
        @AuraEnabled public Decimal populationScore;
        @AuraEnabled public Integer dependencyCount;
        @AuraEnabled public Decimal hideConfidence;
        @AuraEnabled public String  recommendation;
        @AuraEnabled public DateTime lastScored;
    }

    /**
     * Returns all fields on the given object merged with any existing
     * FUT_Field_Config__c tracking records.  Admins see the full picture in
     * one call.
     *
     * @param objectApiName  e.g. 'Opportunity'
     */
    @AuraEnabled(cacheable=false)
    public static List<FieldDiscoveryRow> getFieldsForDiscovery(String objectApiName) {

        // Load all existing configs
        Map<String, FUT_Field_Config__c> existingByField = new Map<String, FUT_Field_Config__c>();
        for (FUT_Field_Config__c fc : [
                SELECT Id, Field_API_Name__c, Is_Candidate_Hide__c,
                       Population_Score__c, Dependency_Count__c,
                       Overall_Hide_Confidence__c, Recommendation__c, Last_Scored__c
                FROM FUT_Field_Config__c
                WHERE Object_API_Name__c = :objectApiName]) {
            existingByField.put(fc.Field_API_Name__c, fc);
        }

        // Describe fields
        List<FieldDiscoveryService.FieldDescriptor> descriptors =
            FieldDiscoveryService.getFieldDescriptions(objectApiName);

        List<FieldDiscoveryRow> rows = new List<FieldDiscoveryRow>();
        for (FieldDiscoveryService.FieldDescriptor fd : descriptors) {
            if (fd.isDeprecated) continue;

            FieldDiscoveryRow row   = new FieldDiscoveryRow();
            row.fieldApiName        = fd.apiName;
            row.fieldLabel          = fd.label;
            row.fieldType           = fd.fieldType;
            row.isCustom            = fd.isCustom;

            FUT_Field_Config__c fc  = existingByField.get(fd.apiName);
            if (fc != null) {
                row.isTracked         = true;
                row.isCandidateHide   = fc.Is_Candidate_Hide__c;
                row.fieldConfigId     = fc.Id;
                row.populationScore   = fc.Population_Score__c;
                row.dependencyCount   = fc.Dependency_Count__c != null
                                        ? (Integer) fc.Dependency_Count__c : null;
                row.hideConfidence    = fc.Overall_Hide_Confidence__c;
                row.recommendation    = fc.Recommendation__c;
                row.lastScored        = fc.Last_Scored__c;
            } else {
                row.isTracked       = false;
                row.isCandidateHide = false;
            }
            rows.add(row);
        }

        return rows;
    }

    // -------------------------------------------------------------------------
    // Upsert a field config
    // -------------------------------------------------------------------------

    /**
     * Creates or updates a FUT_Field_Config__c record.  Admins call this when
     * they check "Track this field" or "Mark as candidate hide" in the UI.
     *
     * @param objectApiName   SObject API name
     * @param fieldApiName    Field API name
     * @param fieldLabel      Field label
     * @param fieldType       Apex field type string
     * @param isCandidateHide Whether to mask this field for pilot users
     * @param isActive        Whether to actively collect telemetry
     * @return                Id of the saved FUT_Field_Config__c record
     */
    @AuraEnabled
    public static String saveFieldConfig(
            String  objectApiName,
            String  fieldApiName,
            String  fieldLabel,
            String  fieldType,
            Boolean isCandidateHide,
            Boolean isActive) {

        // Look for existing record
        List<FUT_Field_Config__c> existing = [
            SELECT Id FROM FUT_Field_Config__c
            WHERE Object_API_Name__c = :objectApiName
            AND   Field_API_Name__c  = :fieldApiName
            LIMIT 1
        ];

        FUT_Field_Config__c fc;
        if (existing.isEmpty()) {
            fc = new FUT_Field_Config__c(
                Name                = objectApiName + '.' + fieldApiName,
                Object_API_Name__c  = objectApiName,
                Field_API_Name__c   = fieldApiName,
                Field_Label__c      = fieldLabel,
                Field_Type__c       = fieldType,
                Is_Candidate_Hide__c = isCandidateHide,
                Is_Tracking_Active__c = isActive
            );
            insert fc;
        } else {
            fc = new FUT_Field_Config__c(
                Id                   = existing[0].Id,
                Field_Label__c       = fieldLabel,
                Field_Type__c        = fieldType,
                Is_Candidate_Hide__c = isCandidateHide,
                Is_Tracking_Active__c = isActive
            );
            update fc;
        }

        return fc.Id;
    }

    // -------------------------------------------------------------------------
    // Scoring triggers
    // -------------------------------------------------------------------------

    /**
     * Triggers asynchronous population scoring for all tracked fields on an object.
     * Kicks off FieldScoringService.scoreAllFieldsAsync (future method).
     *
     * @param objectApiName  SObject API name
     */
    @AuraEnabled
    public static void runScoringForObject(String objectApiName) {
        FieldScoringService.scoreAllFieldsAsync(objectApiName);
    }

    /**
     * Runs population scoring for a single field synchronously and returns
     * the updated score.  Only safe for one-off calls (e.g. "Refresh" button).
     *
     * @param fieldConfigId   Id of FUT_Field_Config__c
     * @return                Updated population score percentage
     */
    @AuraEnabled
    public static Decimal refreshPopulationScore(String fieldConfigId) {
        FUT_Field_Config__c fc = [
            SELECT Id, Object_API_Name__c, Field_API_Name__c
            FROM FUT_Field_Config__c
            WHERE Id = :fieldConfigId LIMIT 1
        ];

        Decimal score = FieldDiscoveryService.calculatePopulationScore(
            fc.Object_API_Name__c, fc.Field_API_Name__c);

        fc.Population_Score__c = score >= 0 ? score : null;
        update fc;

        return score;
    }

    // -------------------------------------------------------------------------
    // Dependency refresh (kicks off a Queueable with callout)
    // -------------------------------------------------------------------------

    /**
     * Enqueues a dependency check for the given field config.  The Queueable
     * (DependencyRefreshJob) will update Has_*_Dependency__c fields and
     * re-score the field.
     *
     * @param fieldConfigId   Id of FUT_Field_Config__c
     */
    @AuraEnabled
    public static void enqueueDependencyRefresh(String fieldConfigId) {
        System.enqueueJob(new DependencyRefreshJob(fieldConfigId));
    }
}
