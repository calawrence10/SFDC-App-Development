/**
 * FieldScoringService
 *
 * Calculates the composite "Hide Confidence Score" (0–100) for a field:
 *
 *   Score = (population_weight × pop_score)
 *         + (dependency_weight × dep_score)
 *         + (interaction_weight × interaction_score)
 *
 * Weight defaults (adjustable via Custom Metadata in v2):
 *   population   → 40 %
 *   dependency   → 35 %
 *   interaction  → 25 %
 *
 * A HIGH score means the field is a GOOD candidate to hide (low population,
 * few dependencies, few reveals).
 *
 * Can be invoked:
 *  (a) synchronously for a single field
 *  (b) as a Batchable for all tracked fields on an object
 */
public with sharing class FieldScoringService implements Database.Batchable<SObject> {

    // Scoring weights (must sum to 1.0)
    private static final Decimal W_POPULATION   = 0.40;
    private static final Decimal W_DEPENDENCY   = 0.35;
    private static final Decimal W_INTERACTION  = 0.25;

    // Penalty per dependency (dependency score is inverse)
    private static final Integer MAX_DEPS_FOR_ZERO_SCORE = 5;

    // Thresholds for final recommendation
    private static final Decimal SAFE_THRESHOLD   = 70.0;
    private static final Decimal REVIEW_THRESHOLD = 40.0;

    private String targetObjectName;

    public FieldScoringService(String objectName) {
        this.targetObjectName = objectName;
    }

    // -------------------------------------------------------------------------
    // Batchable implementation
    // -------------------------------------------------------------------------

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator(
            'SELECT Id, Field_API_Name__c, Object_API_Name__c, '
            + 'Population_Score__c, Dependency_Count__c, '
            + 'Has_Report_Dependency__c, Has_Flow_Dependency__c, '
            + 'Has_Validation_Rule_Dependency__c, Has_Formula_Dependency__c, '
            + 'Layout_Count__c, Total_Reveals__c, Unique_Revealers__c '
            + 'FROM FUT_Field_Config__c '
            + 'WHERE Object_API_Name__c = :targetObjectName '
            + 'AND Is_Tracking_Active__c = true'
        );
    }

    public void execute(Database.BatchableContext bc, List<FUT_Field_Config__c> scope) {
        List<FUT_Field_Config__c> toUpdate = new List<FUT_Field_Config__c>();
        for (FUT_Field_Config__c fc : scope) {
            scoreField(fc);
            toUpdate.add(fc);
        }
        update toUpdate;
    }

    public void finish(Database.BatchableContext bc) {
        System.debug('FUT FieldScoring batch complete for ' + targetObjectName);
    }

    // -------------------------------------------------------------------------
    // Single-field scoring (synchronous)
    // -------------------------------------------------------------------------

    /**
     * Computes and writes the composite score + recommendation to the given
     * FUT_Field_Config__c record. Does NOT DML — caller must update.
     *
     * @param fc  The FUT_Field_Config__c record to score (must have all score-
     *            related fields populated prior to this call)
     */
    public static void scoreField(FUT_Field_Config__c fc) {

        // 1 — Population sub-score: low population → high hide confidence
        Decimal popRaw = fc.Population_Score__c != null ? fc.Population_Score__c : 0;
        // A field with 0% population = perfect hide candidate (score 100)
        // A field with 100% population = never empty (score 0)
        Decimal popSubScore = 100 - popRaw;   // simple inversion

        // 2 — Dependency sub-score: fewer deps → higher hide confidence
        Integer deps = fc.Dependency_Count__c != null ? (Integer) fc.Dependency_Count__c : 0;
        Decimal depSubScore = Math.max(0, 100 - (deps * (100 / MAX_DEPS_FOR_ZERO_SCORE)));

        // 3 — Interaction sub-score: fewer reveals → higher hide confidence
        Integer reveals = fc.Total_Reveals__c != null ? (Integer) fc.Total_Reveals__c : 0;
        // Treat 0 reveals as 100 (best), ≥ 10 reveals as 0 (worst)
        Decimal interactionSubScore = Math.max(0, 100 - (reveals * 10));

        // 4 — Composite
        Decimal composite = (W_POPULATION  * popSubScore)
                          + (W_DEPENDENCY  * depSubScore)
                          + (W_INTERACTION * interactionSubScore);

        fc.Overall_Hide_Confidence__c = composite.setScale(1);
        fc.Last_Scored__c             = System.now();

        // 5 — Recommendation
        if (composite >= SAFE_THRESHOLD) {
            fc.Recommendation__c = 'Safe to Hide';
        } else if (composite >= REVIEW_THRESHOLD) {
            fc.Recommendation__c = 'Review Needed';
        } else {
            fc.Recommendation__c = 'Keep';
        }
    }

    // -------------------------------------------------------------------------
    // Score all tracked fields synchronously (for small objects only)
    // -------------------------------------------------------------------------

    /**
     * Fetches and scores all active FUT_Field_Config__c records for the given
     * object without using batch.  Suitable for objects with ≤ 200 tracked fields.
     *
     * @param objectName   API name of the SObject
     */
    @future
    public static void scoreAllFieldsAsync(String objectName) {
        List<FUT_Field_Config__c> configs = [
            SELECT Id, Field_API_Name__c, Object_API_Name__c,
                   Population_Score__c, Dependency_Count__c,
                   Has_Report_Dependency__c, Has_Flow_Dependency__c,
                   Has_Validation_Rule_Dependency__c, Has_Formula_Dependency__c,
                   Layout_Count__c, Total_Reveals__c, Unique_Revealers__c
            FROM FUT_Field_Config__c
            WHERE Object_API_Name__c = :objectName
            AND   Is_Tracking_Active__c = true
            LIMIT 200
        ];

        for (FUT_Field_Config__c fc : configs) {
            scoreField(fc);
        }

        if (!configs.isEmpty()) {
            update configs;
        }
    }
}
