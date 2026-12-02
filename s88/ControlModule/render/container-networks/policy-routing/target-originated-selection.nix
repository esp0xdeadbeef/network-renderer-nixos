{
  lib,
  interfaces,
  renderedInterfaceNames,
  targetOriginatedSelection,
}:

let
  traceId = "FS-315-HDS-010-SDS-010-SMS-020";
  interfaceNames = builtins.attrNames interfaces;

  selection = targetOriginatedSelection;

  absent = selection == null;

  ownerInterfaceForKey =
    let
      named = selection.ownerInterface or null;
      byName = if builtins.isString named && builtins.hasAttr named interfaces then [ named ] else [ ];
      byTable = lib.filter (
        ifName: (interfaces.${ifName}.policyRoutingAllocation.tableId or null) == selection.tableId
      ) interfaceNames;
      matches = if byName != [ ] then byName else byTable;
    in
    # ONE INTERFACE OR A NAMED FAILURE. `length >= 1 then head` answered with the
    # first of several and hid the conflict; a selection that resolves to two
    # interfaces is not resolvable, and the message says which.
    if builtins.length matches == 1 then
      builtins.head matches
    else if matches == [ ] then
      throw "${traceId}: target-originated selection does not resolve to a rendered interface"
    else
      throw "${traceId}: target-originated selection resolves to ${toString (builtins.length matches)} rendered interfaces; the renderer will not choose one";

  _shape =
    if absent then
      true
    else if !(builtins.isAttrs selection) then
      throw "${traceId}: targetOriginatedSelection must be an attribute set or absent, got ${builtins.typeOf selection}"
    else if (selection.source or null) != "control-plane-model" then
      throw "${traceId}: targetOriginatedSelection.source must be 'control-plane-model'"
    else if !(builtins.isInt (selection.tableId or null)) || selection.tableId <= 0 then
      throw "${traceId}: targetOriginatedSelection.tableId must be a positive integer"
    else if
      !(builtins.isInt (selection.mainSelectionPriority or null)) || selection.mainSelectionPriority <= 0
    then
      throw "${traceId}: targetOriginatedSelection.mainSelectionPriority must be a positive integer"
    else if
      !(builtins.isInt (selection.selectionPriority or null)) || selection.selectionPriority <= 0
    then
      throw "${traceId}: targetOriginatedSelection.selectionPriority must be a positive integer"
    else if selection.selectionPriority <= selection.mainSelectionPriority then
      throw "${traceId}: targetOriginatedSelection context selection must follow the main fallthrough"
    else
      true;

  rules = [
    {
      Family = "both";
      Priority = selection.mainSelectionPriority;
      Table = 254;
    }
    {
      Family = "both";
      Priority = selection.selectionPriority;
      Table = selection.tableId;
    }
  ];

  rule = rules;
in
builtins.seq _shape {
  rulesByInterface =
    if selection == null then
      { }
    else
      {
        ${ownerInterfaceForKey} = rules;
      };
}
