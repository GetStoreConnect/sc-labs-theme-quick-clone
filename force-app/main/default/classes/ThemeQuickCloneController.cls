/**
 * ThemeQuickCloneController — behind the "Quick Clone" list-view button on
 * s_c__Theme__c.
 *
 * The button is a URL list button that passes the selected record ids to this
 * page as "?ids=id1,id2,...". We read them from the page parameter rather than
 * StandardSetController.getSelected(), because getSelected() returns nothing in
 * Lightning Experience (a known Salesforce limitation). Each selected theme is
 * cloned via ThemeQuickClone.cloneTheme (naming each copy "<name> copy"), then
 * we return to the Themes list view. Each clone shows "(building)" until its
 * children finish copying.
 */
public with sharing class ThemeQuickCloneController {

    public PageReference quickClone() {
        List<Id> themeIds = selectedIds();
        if (themeIds.isEmpty()) {
            ApexPages.addMessage(new ApexPages.Message(
                ApexPages.Severity.WARNING, 'Select at least one theme, then click Quick Clone.'));
            return null;
        }
        for (Id themeId : themeIds) {
            ThemeQuickClone.cloneTheme(themeId);   // quick clone -> "<name> copy"
        }
        PageReference listView = new PageReference('/' + s_c__Theme__c.SObjectType.getDescribe().getKeyPrefix() + '/o');
        listView.setRedirect(true);
        return listView;
    }

    private List<Id> selectedIds() {
        List<Id> ids = new List<Id>();
        String raw = ApexPages.currentPage().getParameters().get('ids');
        if (String.isBlank(raw)) return ids;
        for (String piece : raw.split(',')) {
            String trimmed = piece.trim();
            if (String.isBlank(trimmed)) continue;
            try {
                ids.add((Id) trimmed);
            } catch (System.StringException ignored) {
                // not a valid Id — skip it
            }
        }
        return ids;
    }
}
