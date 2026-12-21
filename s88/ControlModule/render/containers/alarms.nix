{ lib, renderedModel }:

let
  isa = import ../../alarm/isa18.nix { inherit lib; };

  edgeAdvertisementModel =
    if renderedModel.enableEdgeServices or false then
      import ../../access/lookup/advertisements.nix {
        inherit lib;
        containerModel = renderedModel;
      }
    else
      {
        alarms = [ ];
        warnings = [ ];
      };
in
isa.mergeModels [ edgeAdvertisementModel ]
