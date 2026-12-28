# LuLu imports a dictionary keyed by directory glob or signed process identity.
let
  block = key: path: name: uuid: {
    ${key} = [
      {
        inherit
          key
          path
          name
          uuid
          ;
        type = 3; # User rules preserve LuLu's system rules on import.
        scope = 0; # Process
        action = 0; # Block
        endpointAddr = "*";
        endpointPort = "*";
      }
    ];
  };
  app =
    name:
    let
      path = "/Applications/Microsoft ${name}.app/Contents/*";
    in
    block path path "Microsoft ${name}";
  licensing =
    version:
    let
      id = "com.microsoft.office.licensing${version}.helper";
      key = "${id}:Developer ID Application: Microsoft Corporation (UBF8T346G9)";
    in
    block key "/Library/PrivilegedHelperTools/${id}" id;
in
app "Word" "60BE3016-221F-4025-A3BC-20B9AEB47291"
// app "Excel" "7B6E8ED4-FB14-4AC2-87E0-2BE91F87B7A3"
// app "PowerPoint" "330FAA8A-550E-45C1-8619-54D0EF237B89"
// licensing "V2" "28545637-A477-4D52-8EAA-A4ECA3D4EBFC"
// licensing "V3" "386D46B5-E86C-4785-A42A-ABEDB0D0DE6B"
