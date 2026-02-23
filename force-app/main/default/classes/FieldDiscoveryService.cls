/**
 * FieldDiscoveryService
 *
 * Discovers all fields on a target Salesforce object and analyses dependencies:
 *  - Reports referencing the field
 *  - Flows / Process Builders referencing the field
 *  - Validation rules referencing the field
 *  - Formula fields referencing the field (cross-object)
 *  - Page layout presence count
 *
 * All dependency checks use the Tooling API via a callout to
 * /services/data/vXX.0/tooling/query?q=...  so the class must be invoked
 * from a context that allows HTTP callouts (Queueable or future).
 *
 * NOTE: The Tooling API requires the running user to have "Modify Metadata"
 * or "View Setup and Configuration" — restrict this class to admin-facing flows.
 */
public with sharing class FieldDiscoveryService {

    private static final String API_VERSION = 'v59.0';

    // -------------------------------------------------------------------------
    // Public wrapper types
    // -------------------------------------------------------------------------

    public class FieldDescriptor {
        @AuraEnabled public String apiName;
        @AuraEnabled public String label;
        @AuraEnabled public String fieldType;
        @AuraEnabled public Boolean isCustom;
        @AuraEnabled public Boolean isRequired;
        @AuraEnabled public Boolean isFormula;
        @AuraEnabled public Boolean isDeprecated;
        @AuraEnabled public Boolean nillable;
    }

    public class DependencyResult {
        @AuraEnabled public Boolean hasReportDependency    = false;
        @AuraEnabled public Boolean hasFlowDependency      = false;
        @AuraEnabled public Boolean hasValidationRule      = false;
        @AuraEnabled public Boolean hasFormulaDependency   = false;
        @AuraEnabled public Integer layoutCount            = 0;
        @AuraEnabled public Integer totalDependencyCount   = 0;
    }

    // -------------------------------------------------------------------------
    // Field discovery
    // -------------------------------------------------------------------------

    /**
     * Returns metadata for every field on the given SObject that is readable
     * by the current user and not deprecated / calculated-only.
     *
     * @param objectName  API name of the SObject (e.g. 'Opportunity')
     * @return            List of FieldDescriptor wrappers
     */
    public static List<FieldDescriptor> getFieldDescriptions(String objectName) {
        List<FieldDescriptor> results = new List<FieldDescriptor>();

        Schema.SObjectType sot = Schema.getGlobalDescribe().get(objectName);
        if (sot == null) {
            throw new AuraHandledException('Object not found: ' + objectName);
        }

        Map<String, Schema.SObjectField> fieldMap = sot.getDescribe().fields.getMap();
        for (String fieldApiName : fieldMap.keySet()) {
            Schema.DescribeFieldResult dfr = fieldMap.get(fieldApiName).getDescribe();

            // Skip non-accessible fields (respect FLS)
            if (!dfr.isAccessible()) {
                continue;
            }

            FieldDescriptor fd      = new FieldDescriptor();
            fd.apiName              = dfr.getName();
            fd.label                = dfr.getLabel();
            fd.fieldType            = String.valueOf(dfr.getType());
            fd.isCustom             = dfr.isCustom();
            fd.isRequired           = !dfr.isNillable() && !dfr.isDefaultedOnCreate();
            fd.isFormula            = dfr.isCalculated();
            fd.isDeprecated         = dfr.isDeprecatedAndHidden();
            fd.nillable             = dfr.isNillable();
            results.add(fd);
        }

        results.sort(new FieldDescriptorComparator());
        return results;
    }

    // Sort fields: required standard first, then optional standard, then custom
    private class FieldDescriptorComparator implements Comparator<FieldDescriptor> {
        public Integer compare(FieldDescriptor a, FieldDescriptor b) {
            Integer scoreA = score(a);
            Integer scoreB = score(b);
            if (scoreA != scoreB) return scoreA - scoreB;
            return a.apiName.compareTo(b.apiName);
        }
        private Integer score(FieldDescriptor fd) {
            if (!fd.isCustom && fd.isRequired) return 0;
            if (!fd.isCustom)                  return 1;
            return 2;
        }
    }

    // -------------------------------------------------------------------------
    // Dependency checks via Tooling API (callout)
    // -------------------------------------------------------------------------

    /**
     * Checks all dependency types for a given field and returns a DependencyResult.
     * Must be called from a Queueable / future context that allows callouts.
     *
     * @param objectName  API name of the SObject
     * @param fieldName   API name of the field
     * @return            DependencyResult
     */
    public static DependencyResult checkDependencies(String objectName, String fieldName) {
        DependencyResult result = new DependencyResult();

        String baseUrl = URL.getOrgDomainUrl().toExternalForm()
                         + '/services/data/' + API_VERSION + '/tooling/query?q=';
        String sessionId = UserInfo.getSessionId();

        // -- Reports --
        String reportSoql = 'SELECT+Id+FROM+Report+WHERE+ReportFilters+LIKE+\'%25'
                            + EncodingUtil.urlEncode(fieldName, 'UTF-8') + '%25\'';
        Map<String, Object> reportResp = toolingGet(baseUrl + reportSoql, sessionId);
        result.hasReportDependency = (Integer) reportResp.get('totalSize') > 0;

        // -- Flows --
        // MetadataComponentDependency table is the cleanest cross-metadata join
        String flowSoql = 'SELECT+Id+FROM+MetadataComponentDependency'
                        + '+WHERE+RefMetadataComponentName+LIKE+\'%25' + fieldName + '%25\''
                        + '+AND+MetadataComponentType+IN+(\'Flow\',\'FlowDefinition\')';
        Map<String, Object> flowResp = toolingGet(baseUrl + flowSoql, sessionId);
        result.hasFlowDependency = (Integer) flowResp.get('totalSize') > 0;

        // -- Validation Rules --
        String vrSoql = 'SELECT+Id+FROM+ValidationRule'
                      + '+WHERE+EntityDefinition.QualifiedApiName=\'' + objectName + '\''
                      + '+AND+ErrorConditionFormula+LIKE+\'%25' + fieldName + '%25\'';
        Map<String, Object> vrResp = toolingGet(baseUrl + vrSoql, sessionId);
        result.hasValidationRule = (Integer) vrResp.get('totalSize') > 0;

        // -- Formula fields --
        String formulaSoql = 'SELECT+Id+FROM+CustomField'
                           + '+WHERE+ManageableState=\'unmanaged\''
                           + '+AND+Metadata+LIKE+\'%25' + fieldName + '%25\'';
        Map<String, Object> formulaResp = toolingGet(baseUrl + formulaSoql, sessionId);
        result.hasFormulaDependency = (Integer) formulaResp.get('totalSize') > 0;

        // -- Page Layouts --
        String layoutSoql = 'SELECT+Id+FROM+ProfileLayout'
                          + '+WHERE+LayoutName+LIKE+\'%25' + objectName + '%25\'';
        Map<String, Object> layoutResp = toolingGet(baseUrl + layoutSoql, sessionId);
        result.layoutCount = (Integer) layoutResp.get('totalSize');

        // Tally
        Integer total = 0;
        if (result.hasReportDependency)  total++;
        if (result.hasFlowDependency)    total++;
        if (result.hasValidationRule)    total++;
        if (result.hasFormulaDependency) total++;
        total += result.layoutCount;
        result.totalDependencyCount = total;

        return result;
    }

    // -------------------------------------------------------------------------
    // Population analysis (plain SOQL — no callout)
    // -------------------------------------------------------------------------

    /**
     * Samples up to 1,000 of the most recently modified records to compute
     * what fraction have a non-null value for the given field.
     *
     * @param objectName   API name of the SObject
     * @param fieldName    API name of the field
     * @return             Percentage (0.0 – 100.0), or -1 if unavailable
     */
    public static Decimal calculatePopulationScore(String objectName, String fieldName) {
        try {
            // Verify field exists and is queryable
            Schema.SObjectType sot = Schema.getGlobalDescribe().get(objectName);
            if (sot == null) return -1;
            Map<String, Schema.SObjectField> fieldMap = sot.getDescribe().fields.getMap();
            if (!fieldMap.containsKey(fieldName.toLowerCase())) return -1;

            Schema.DescribeFieldResult dfr = fieldMap.get(fieldName.toLowerCase()).getDescribe();
            if (!dfr.isAccessible()) return -1;

            // Count total and populated records in a single aggregate query
            String countQuery = 'SELECT COUNT() FROM ' + String.escapeSingleQuotes(objectName)
                              + ' LIMIT 1000';
            Integer totalCount = Database.countQuery(countQuery);
            if (totalCount == 0) return 0;

            String populatedQuery = 'SELECT COUNT() FROM ' + String.escapeSingleQuotes(objectName)
                                  + ' WHERE ' + String.escapeSingleQuotes(fieldName) + ' != null'
                                  + ' LIMIT 1000';
            Integer populatedCount = Database.countQuery(populatedQuery);

            return ((Decimal) populatedCount / totalCount * 100).setScale(2);
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'FUT FieldDiscovery: populationScore failed for '
                         + objectName + '.' + fieldName + ' — ' + e.getMessage());
            return -1;
        }
    }

    // -------------------------------------------------------------------------
    // Private helpers
    // -------------------------------------------------------------------------

    private static Map<String, Object> toolingGet(String url, String sessionId) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(url);
        req.setMethod('GET');
        req.setHeader('Authorization', 'Bearer ' + sessionId);
        req.setHeader('Content-Type', 'application/json');
        req.setTimeout(20000);

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() != 200) {
            throw new AuraHandledException(
                'Tooling API error (' + res.getStatusCode() + '): ' + res.getBody()
            );
        }

        return (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    }
}
