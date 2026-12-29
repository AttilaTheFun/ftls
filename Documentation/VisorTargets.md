# Visor Swift targets

At [Visor 9087f9d6](https://github.com/AttilaTheFun/visor/tree/9087f9d6393a58445e96975a73317c3e080135f8),
Bazel configured **nine stock SwiftCompile actions with 339 distinct
Swift inputs** for Linux ARM64 headless. The executable takes four
sources of its own. Its eight Visor library inputs include the Isomer
camera and pasteboard implementations and VisorSpeechModels. Keep all
three in the migration audit, along with the five modules covered by the
[earlier mixed build](Applications.md#messagecache-and-visorui).

The source counts below come from the stock action graph. A blank cell
means that configuration did not compile the target. This query measures
planned inputs. Use the execution log, manifests and linked symbols to
establish which compiler actually produced the code.

## Reading the tables

The unconfigured query found 43 Swift libraries, seven binaries, three
Swift protobuf targets and one shared library. The tables include all 54
rules. Each dependency column lists direct in-repository `deps` across
all branches of `select`. Module names stand for the corresponding targets.
Other labels include C libraries and build settings. An em dash means
there were no local entries in that attribute. SDKs, external packages,
resource rules, C interop hints, build tools and test targets are outside
this inventory.

For Linux headless, `//:camera` and `//:pasteboard` resolve to their
Isomer implementations. VisorServices omits the Apple sources and the
VisorSSH dependency. The three protobuf targets use generated sources.
Their checked-in SwiftPM counterparts would double count the same code.

## Application rules under `//applications/`

| Target | Module or product | Headless files | Local dependencies |
| --- | --- | ---: | --- |
| `relay_client:relay-client` | RelayClientMain |  | VisorRelayClient |
| `visor_agent_host:visor_agent_host_lib` | VisorAgentHostMain |  | VisorMCPBridge |
| `visor_android:app_swift` | VisorAndroid |  | VisorServicesFFI, VisorClient, VisorServices, VisorUI |
| `visor_android:visor_android_runtime_bindings_native` | visor_android_runtime_bindings_native |  | VisorAndroid, `//applications/visor_android:visor_android_runtime_bindings_adapter`, `//applications/visor_android:visor_android_framework_use_check` |
| `visor_android:visor_android_runtime_bindings_shared_native` | Shared library |  | VisorAndroid, `//applications/visor_android:visor_android_runtime_bindings_adapter`, `//applications/visor_android:visor_android_framework_use_check` |
| `visor_client_linux:native_services` | VisorServicesNative |  | VisorServices |
| `visor_client_linux:visor_client_linux` | VisorDesktop |  | VisorServicesNative, VisorClient, VisorServices, VisorUI |
| `visor_disk_utility:disk_utility_lib` | VisorDiskUtility |  | DiskVolumes |
| `visor_headless:visor_headless` | VisorHeadless | 4 | VisorClient, VisorServices, VisorUI |
| `visor_ios:ios_lib` | VisorIOSHost |  | VisorClient, VisorProtocol, VisorServices, VisorUI, VisorVoice |
| `visor_ios:widget_lib` | VisorWidget |  | — |
| `visor_mac:mac_lib` | VisorMac |  | MessageCache, VisorAgentProxy, VisorAgentProxyHost, VisorClient, VisorContainer, VisorContainerCore, VisorContainerRunner, DiskVolumes, VisorDriver, VisorLaunchAgent, VisorNativeRunner, VisorProtocol, VisorServer, VisorServerApple, VisorServerCLI, VisorServerPOSIX, VisorServices, VisorSocketFile, VisorSpeechModels, VisorSystem, VisorUI, VisorVoice, VisorUpdateInstall |
| `visor_server_linux:visor-server` | VisorServerMain |  | VisorAgentProxyHost, VisorRelayClient, VisorDriver, VisorMCPBridge, VisorNativeRunner, VisorServer, VisorServerCLI, VisorServerLinux |
| `visor_web:app_bridge_all_reactor` | app_bridge_all_reactor |  | VisorWeb |
| `visor_web:app_bridge_reactor` | app_bridge_reactor |  | VisorWeb, `//applications/visor_web:app_bridge_icu` |
| `visor_web:app_lib` | VisorWeb |  | MessageCache, VisorServicesFFI, VisorClient, VisorServices, VisorUI |

## Library rules under `//libraries/`

| Target | Module | Headless files | Local dependencies |
| --- | --- | ---: | --- |
| `claude_transcript:claude_transcript` | ClaudeTranscript |  | — |
| `message_cache:message_cache` | MessageCache | 10 | VisorProtocol |
| `visor_agent:visor_agent` | VisorAgent |  | ClaudeTranscript, MessageCache, VisorProtocol, VisorSystem |
| `visor_agent_proxy:visor_agent_proxy` | VisorAgentProxy |  | `//libraries/visor_agent_proxy:agent_proxy_c` |
| `visor_agent_proxy:visor_agent_proxy_host` | VisorAgentProxyHost |  | VisorAgentProxy, VisorLaunchAgent, VisorProtocol, VisorServer |
| `visor_agent_proxy:visor_relay_client` | VisorRelayClient |  | `//libraries/visor_agent_proxy:relay_client_c`, VisorAgentProxy |
| `visor_camera:visor_camera` | VisorCamera |  | `//:swift_ui` |
| `visor_camera_isomer:isomer_camera` | VisorCamera | 1 | — |
| `visor_client:visor_client` | VisorClient | 69 | `//:swift_ui`, MessageCache, VisorProtocol, VisorServices |
| `visor_client_proto:visor_client_grpc_client` | VisorClientGRPCClient |  | VisorClientProto |
| `visor_client_proto:visor_client_grpc_server` | VisorClientGRPCServer |  | VisorClientProto |
| `visor_client_proto:visor_client_proto` | VisorClientProto |  | — |
| `visor_container:visor_container` | VisorContainer |  | VisorContainerCore |
| `visor_container:visor_container_core` | VisorContainerCore |  | VisorAgentProxy, `//libraries/visor_agent_proxy:agent_proxy_c`, DiskVolumes, VisorProtocol |
| `visor_container:visor_container_runner` | VisorContainerRunner |  | VisorContainerCore, VisorServer |
| `visor_disk_volumes:visor_disk_volumes` | DiskVolumes |  | — |
| `visor_driver:visor_driver` | VisorDriver |  | `//libraries/visor_agent_proxy:agent_proxy_c`, ClaudeTranscript, VisorAgent, VisorMCPBridge, VisorProtocol, VisorServer, VisorSystem |
| `visor_launch_agent:visor_launch_agent` | VisorLaunchAgent |  | VisorProtocol, VisorServer, VisorServerPOSIX |
| `visor_mcp_bridge:visor_mcp_bridge` | VisorMCPBridge |  | VisorProtocol, `//libraries/visor_server_posix:visor_posix_c`, VisorSystem |
| `visor_native_runner:visor_native_runner` | VisorNativeRunner |  | VisorSystem |
| `visor_pasteboard:visor_pasteboard` | VisorPasteboard |  | — |
| `visor_pasteboard_isomer:isomer_pasteboard` | VisorPasteboard | 1 | — |
| `visor_protocol:visor_protocol` | VisorProtocol | 126 | — |
| `visor_server:visor_server` | VisorServer |  | ClaudeTranscript, MessageCache, VisorAgent, VisorProtocol, VisorSystem |
| `visor_server_apple:visor_server_apple` | VisorServerApple |  | ClaudeTranscript, VisorProtocol, VisorServer, VisorServerPOSIX, VisorSystem |
| `visor_server_cli:visor_server_cli` | VisorServerCLI |  | VisorProtocol, VisorServer, VisorSystem |
| `visor_server_linux:visor_server_linux` | VisorServerLinux |  | ClaudeTranscript, VisorServer, VisorServerCLI, VisorServerPOSIX, VisorSystem |
| `visor_server_posix:visor_server_posix` | VisorServerPOSIX |  | `//libraries/visor_server_posix:visor_posix_c`, VisorServer, VisorSystem |
| `visor_services:visor_services` | VisorServices | 20 | VisorSSH |
| `visor_services_ffi:visor_services_ffi` | VisorServicesFFI |  | VisorServices |
| `visor_socket_file:visor_socket_file` | VisorSocketFile |  | VisorProtocol, VisorServices, VisorSystem |
| `visor_speech:visor_speech` | VisorSpeech |  | — |
| `visor_speech_models:visor_speech_models` | VisorSpeechModels | 5 | — |
| `visor_ssh:visor_ssh` | VisorSSH |  | — |
| `visor_system:visor_system` | VisorSystem |  | ClaudeTranscript, VisorProtocol |
| `visor_ui:visor_ui` | VisorUI | 103 | `//:camera`, `//:pasteboard`, `//:swift_ui`, MessageCache, VisorClient, VisorProtocol, VisorServices, VisorSpeechModels |
| `visor_update_install:visor_update_install` | VisorUpdateInstall |  | — |
| `visor_voice:visor_voice` | VisorVoice |  | VisorServices, VisorSpeech, VisorSpeechModels |

## Reproducing the inventory

Run these from the pinned Visor checkout on Linux ARM64. Count the unique
`.swift` arguments per local action. Check that the combined count still
matches the number of distinct paths before reporting a file total.

```sh
bazel query --output=xml 'kind("swift_.*", //applications/... union //libraries/...)' > targets.xml
bazel aquery --config=headless --jobs=4 --local_resources=memory=12000 --symlink_prefix=/ \
  --include_param_files --include_artifacts --output=jsonproto \
  'mnemonic("SwiftCompile.*|SwiftMixed.*", deps(//applications/visor_headless))' > stock.graph
jq -r '
  (.targets | map({key:(.id|tostring),value:.label}) | from_entries) as $targets |
  .actions[] | $targets[.targetId|tostring] as $label |
  select($label|startswith("//")) |
  [$label, .mnemonic, ([.arguments[] | select(endswith(".swift"))] | unique | length)] | @tsv
' stock.graph
```
