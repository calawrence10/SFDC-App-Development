/**
 * DependencyRefreshJob
 *
 * Queueable that performs a callout to the Tooling API to refresh dependency
 * flags on a FUT_Field_Config__c record, then re-scores the field.
 *
 * Enqueued by FieldConfigController.enqueueDependencyRefresh().
 */
public class DependencyRefreshJob implements Queueable, Database.AllowsCallouts {

    private String fieldConfigId;

    public DependencyRefreshJob(String fieldConfigId) {
        this.fieldConfigId = fieldConfigId;
    }

    public void execute(QueueableContext ctx) {
        FUT_Field_Config__c fc = [
            SELECT Id, Object_API_Name__c, Field_API_Name__c,
                   Population_Score__c, Total_Reveals__c, Unique_Revealers__c
            FROM FUT_Field_Config__c
            WHERE Id = :fieldConfigId
            LIMIT 1
        ];

        // Refresh population score
        Decimal popScore = FieldDiscoveryService.calculatePopulationScore(
            fc.Object_API_Name__c, fc.Field_API_Name__c);
        if (popScore >= 0) fc.Population_Score__c = popScore;

        // Refresh dependency flags via Tooling API callout
        try {
            FieldDiscoveryService.DependencyResult deps =
                FieldDiscoveryService.checkDependencies(fc.Object_API_Name__c, fc.Field_API_Name__c);

            fc.Has_Report_Dependency__c           = deps.hasReportDependency;
            fc.Has_Flow_Dependency__c             = deps.hasFlowDependency;
            fc.Has_Validation_Rule_Dependency__c  = deps.hasValidationRule;
            fc.Has_Formula_Dependency__c          = deps.hasFormulaDependency;
            fc.Layout_Count__c                    = deps.layoutCount;
            fc.Dependency_Count__c                = deps.totalDependencyCount;
        } catch (Exception e) {
            // Non-fatal: log and continue with whatever we have
            System.debug(LoggingLevel.WARN,
                'FUT DependencyRefreshJob: callout failed for ' + fieldConfigId
                + ' — ' + e.getMessage());
        }

        // Re-score
        FieldScoringService.scoreField(fc);
        update fc;
    }
}
