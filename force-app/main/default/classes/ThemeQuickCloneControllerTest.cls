@IsTest
private class ThemeQuickCloneControllerTest {

    @IsTest
    static void quickClone_clonesThemesFromIdsParam() {
        s_c__Theme__c seed = new s_c__Theme__c(Name = 'ZZ Ctrl Seed', s_c__Imported__c = true);
        insert seed;

        Test.setCurrentPage(Page.ThemeQuickCloneList);
        ApexPages.currentPage().getParameters().put('ids', seed.Id);
        ThemeQuickCloneController ctrl = new ThemeQuickCloneController();

        Test.startTest();
        PageReference ref = ctrl.quickClone();
        Test.stopTest();

        System.assertNotEquals(null, ref, 'should redirect to the list view after cloning');
        System.assertEquals(1, [SELECT COUNT() FROM s_c__Theme__c WHERE Name LIKE 'ZZ Ctrl Seed copy%'],
            'a clone named "<name> copy (building)" should have been created from the ids param');
    }

    @IsTest
    static void quickClone_warnsWhenNoIds() {
        Test.setCurrentPage(Page.ThemeQuickCloneList);
        ThemeQuickCloneController ctrl = new ThemeQuickCloneController();

        Test.startTest();
        PageReference ref = ctrl.quickClone();
        Test.stopTest();

        System.assertEquals(null, ref, 'no redirect when no ids are passed');
        System.assert(ApexPages.hasMessages(ApexPages.Severity.WARNING), 'should surface a warning');
    }
}
