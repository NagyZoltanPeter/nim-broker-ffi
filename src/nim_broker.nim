## nim_broker — library entry point.
##
## Imports and re-exports all public API.
## Compile with --app:staticLib --noMain to produce libnim_broker.a.

{.push raises: [], gcsafe.}

import ./broker/types
import ./broker/api_event_broker
import ./broker/api_request_broker
import ./broker/dispatcher
import ./module/module_context
import ./module/registry
import ./ffi/buffer
import ./ffi/exports

export types
export api_event_broker
export api_request_broker
export dispatcher
export module_context
export registry
export buffer
export exports

{.pop.}
