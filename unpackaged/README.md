# Not in the package

`s_c__Theme__c` belongs to the StoreConnect managed package, in the `s_c`
namespace. A package cannot contribute components to another package's
namespaced object, so the **Quick Clone** list-view button cannot ship inside
this one. `webLinks/Quick_Clone.webLink-meta.xml` is kept here as a reference
copy of the button that was in use before extraction.

Create it by hand after installing, or skip it entirely - the button is only a
shortcut for `ThemeQuickCloneController`, and the invocable method and Apex
entry points work without it.

## Creating the button

Setup -> Object Manager -> Theme -> Buttons, Links, and Actions -> New Button or Link

| Field | Value |
|---|---|
| Label | `Quick Clone` |
| Name | `Quick_Clone` |
| Display Type | List Button (tick **Display Checkboxes**) |
| Behavior | Display in existing window without sidebar or header |
| Content Source | URL |
| URL | `/apex/ThemeQuickCloneList` |

Then add it to the Themes list view: Object Manager -> Theme -> Search Layouts
-> List View -> add **Quick Clone** to the selected buttons.

The controller reads the selected ids from the `ids` URL parameter rather than
`StandardSetController.getSelected()`, which returns nothing in Lightning
Experience. A List Button with checkboxes passes `?ids=id1,id2,...`
automatically.
