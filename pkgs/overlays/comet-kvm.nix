{
  src,
  version,
  lib,
  python3Packages,
}:
# TODO: community MCP — check periodically for an official GL.iNet alternative
python3Packages.buildPythonApplication {
  pname = "comet-kvm";
  inherit src version;
  pyproject = true;

  build-system = [ python3Packages.hatchling ];

  # Upstream caps at the majors it was written against; its tests below
  # prove the newer ones nixpkgs ships.
  pythonRelaxDeps = [
    "av"
    "pillow"
  ];

  dependencies = with python3Packages; [
    # Written against FastMCP, which mcp 2 renamed.
    mcp_1
    aiohttp
    anyio
    pydantic
    av
    pillow
  ];

  # Upstream's tests drive a loopback fake Comet over real HTTP and WebSocket.
  nativeCheckInputs = [ python3Packages.pytestCheckHook ];
  # The input lock lives in XDG_STATE_HOME.
  preCheck = "export XDG_STATE_HOME=$TMPDIR";

  meta = {
    description = "MCP server for GL.iNet Comet KVMs";
    homepage = "https://github.com/AVGVSTVS96/comet-kvm-plugin";
    license = lib.licenses.mit;
    mainProgram = "comet-kvm";
  };
}
