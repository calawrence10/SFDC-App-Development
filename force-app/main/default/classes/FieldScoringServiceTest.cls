/**
 * FieldScoringServiceTest
 *
 * Unit tests for FieldScoringService — verifies composite score computation,
 * recommendation thresholds, and the async wrapper.
 */
@IsTest
private class FieldScoringServiceTest {

    // -------------------------------------------------------------------------
    // Helper
    // -------------------------------------------------------------------------

    private static FUT_Field_Config__c makeConfig(
            Decimal popScore, Integer depCount, Integer reveals) {

        FUT_Field_Config__c fc = new FUT_Field_Config__c(
            Name                    = 'Opportunity.TestField__c',
            Object_API_Name__c      = 'Opportunity',
            Field_API_Name__c       = 'TestField__c',
            Field_Label__c          = 'Test Field',
            Field_Type__c           = 'Text',
            Is_Tracking_Active__c   = true,
            Is_Candidate_Hide__c    = true,
            Population_Score__c     = popScore,
            Dependency_Count__c     = depCount,
            Total_Reveals__c        = reveals
        );
        insert fc;
        return fc;
    }

    // -------------------------------------------------------------------------
    // Score computation
    // -------------------------------------------------------------------------

    @IsTest
    static void testPerfectHideCandidate() {
        // 0% population, 0 deps, 0 reveals → score should be close to 100
        FUT_Field_Config__c fc = makeConfig(0, 0, 0);
        FieldScoringService.scoreField(fc);

        System.assertEquals(100.0, fc.Overall_Hide_Confidence__c,
            'A field with 0% pop, 0 deps, 0 reveals should score 100');
        System.assertEquals('Safe to Hide', fc.Recommendation__c);
        System.assertNotEquals(null, fc.Last_Scored__c);
    }

    @IsTest
    static void testHighlyUsedField() {
        // 95% population, 4 deps, 8 reveals → low hide confidence
        FUT_Field_Config__c fc = makeConfig(95, 4, 8);
        FieldScoringService.scoreField(fc);

        System.assert(fc.Overall_Hide_Confidence__c < 40.0,
            'A heavily used field should score below 40: ' + fc.Overall_Hide_Confidence__c);
        System.assertEquals('Keep', fc.Recommendation__c);
    }

    @IsTest
    static void testMidRangeField() {
        // 50% population, 2 deps, 3 reveals → review needed
        FUT_Field_Config__c fc = makeConfig(50, 2, 3);
        FieldScoringService.scoreField(fc);

        System.assert(
            fc.Overall_Hide_Confidence__c >= 40.0 && fc.Overall_Hide_Confidence__c < 70.0,
            'Mid-range field should be Review Needed: ' + fc.Overall_Hide_Confidence__c
        );
        System.assertEquals('Review Needed', fc.Recommendation__c);
    }

    @IsTest
    static void testNullsHandledGracefully() {
        FUT_Field_Config__c fc = new FUT_Field_Config__c(
            Name               = 'Opportunity.Nulls__c',
            Object_API_Name__c = 'Opportunity',
            Field_API_Name__c  = 'Nulls__c',
            Field_Label__c     = 'Null Test',
            Is_Tracking_Active__c = true
            // All score fields are null
        );
        insert fc;

        Test.startTest();
        FieldScoringService.scoreField(fc);
        Test.stopTest();

        System.assertNotEquals(null, fc.Overall_Hide_Confidence__c,
            'Score should default gracefully when inputs are null');
    }

    // -------------------------------------------------------------------------
    // Async scoring
    // -------------------------------------------------------------------------

    @IsTest
    static void testScoreAllFieldsAsync() {
        FUT_Field_Config__c fc1 = makeConfig(10, 0, 0);
        FUT_Field_Config__c fc2 = makeConfig(80, 3, 5);

        Test.startTest();
        FieldScoringService.scoreAllFieldsAsync('Opportunity');
        Test.stopTest();

        fc1 = [SELECT Overall_Hide_Confidence__c, Recommendation__c FROM FUT_Field_Config__c WHERE Id = :fc1.Id];
        fc2 = [SELECT Overall_Hide_Confidence__c, Recommendation__c FROM FUT_Field_Config__c WHERE Id = :fc2.Id];

        System.assertNotEquals(null, fc1.Overall_Hide_Confidence__c, 'fc1 should be scored');
        System.assertNotEquals(null, fc2.Overall_Hide_Confidence__c, 'fc2 should be scored');
        System.assert(fc1.Overall_Hide_Confidence__c > fc2.Overall_Hide_Confidence__c,
            'Low-usage field should score higher than high-usage field');
    }
}
