# nim-broker-ffi specification

This is a detailed design for implementing a nim library with C++ extension (foreign-function-interface) that aims to ease
the way of specify module/library interface cross languages and cross processes.

## reference repositories

AsyncChannel => /Users/schwarzy/dev/status/nim-async-channels (https://github.com/status-im/nim-async-channels)
Functional FFI demo => /Users/schwarzy/dev/status/nim-binding-demo/libnimdemo (https://github.com/NagyZoltanPeter/nim-binding-demo/tree/main/libnimdemo)
Event/Request-Broker => /Users/schwarzy/dev/status/nwaku/waku/common/broker (https://github.com/logos-messaging/logos-delivery/tree/master/waku/common/broker)

## Target

The design idea is coming from logos-messaging/logos-delivery's EventBroker and RequestBroker design.
We would like to utilize this concept in a broader target.
Original Event/Request-Broker design made possible to decouple service points from consumers but within a single thread.
The concept we would like to reuse is the definition format of EventBroker and RequestBroker.
With that it is possible to fully define module/library API.
Requests are serving for the functional interface of the API - anyone can request data or action from our API.
Requests can transfer optional return values - based on API consideration -> reactive pattern.
Events are implementing pro-active pattern of the API as our libraries are self running (networking) modules it is important 
that we shall be capable to initiate event emit that should be delivered to any consumer interested in, based on subscription.

The key difference from original broker design is that while nim written libraries can naturally use these constructs, in the background
we can connect them to other - for now C++ - written modules.
This is not a simple functional export from nim to C/C++ but rather a buffered (encoded) tunnel.
It is becuase our nim module must always run on its own thread.
(The base of this design can be examined in nim-binding-demo - that implements quite similar concept but based on functional interface).
Own nim thread must always be separated and protected from users of the module, because any blocking call can negatively influence chronos async loop, 
and can result undefined behavior in our network data processing tasks.

Important that we always must have a core owner object that represents the module. Any user of the module can instantiate limited number of instances of the module.
Each module is running its own thread context - identified by a unique ID - and that ID will be hidden included in all API calls.

We will use AsyncChannel nim implementation to asyncronously and without blocking communicate between caller (API call iniitiator) and module's thread.
Each module will maintain a secondary thread to use for Event emitting (as also allow asynchron processing events on the library user side).
All thread communication must happen via AsyncChannel's.

The other key point of the desing, that macros will be written that enrich the EventBroker and RequestBroker's definitions.
The macro - similarly how it is used in orginal logos-delivery Brokers - will generate stub code for FFI purposes.
- EventBroker has it's type definition which defines the data that an event can carry
   - we need to generate encoder/decoder functions for the event's data. 
      - we shall use now CBOR schema now (but must be switchable to json or protobuf later if needed).
      - encoder / decoder must work standalone without language independent description or definition 
        (we assume the source of thruth is the event definition for all sides)
      - the output of the encoder and the source of the decoder is a flat memory buffer, and a Event name string (name of the EventBroker class) as identifier.
- RequestBroker works the same but significant difference is:
  - Type definition of the Request serves as return value and as such optional to be given (such a request is a fire-and-forget type of non-blocking async pattern).
  - functional `signature` definitions (may have different variants - based on inpout arguments) must also be embedable into a buffer.
    - for such we need to secretely generate corresponding data record types (one for each signature type - but considering always allow no-argument request call signature).
    - such a signature encoding will be similar to c++ name mangling but simpler - the buffer identifier will be the RequestBroker class name with `#` + index of the signature in the list.
    - consider support only 3 signatures for now for any RequestBroker.
- Besides that macro must generate same type of functional interface for the brokers:
  - EventBroker - `listen`, `dropListener` and `emit` interfaces and its variants just like in original concept.
  - RequestBroker - 'setProvider', `dropProvider`, `request` interfaces and variants just like in original RequestBroker.
  - those interfaces will serve to implement module's API functionality.
- with the macro we will generate to glue code that connects the Event/Request-Broker to the FFI thread interface.
  - each Broker must register itself into the thread local registry of the FFI thread context.
  - that registry will be used for dispatching incoming requests and outgoing events on the specific end. (Request-name + buffer / Event-name + buffer are transfered between initiator thread
    and consumer or serving thread)

 ### FFI module context - thread context:
 - this is the exactly exposed sing point interface to any API defined by the brokers.
 - the communication point is Broker-name + buffer.
 - asyncChannel type follows this pattern - enabling a simple type interface for all inter thread communications.
   - those channels will serve as multi-producer-single-consumer queuing pattern.
 - The Module's thread's dispatcher must check its registry if the broker is available to call.
   - towards nim module it must be a blocking call on the caller side (that enqueues the request) while dispatcher will answer if the request is possible or failure message.
     - also it shall be a blocking call in case the request must return some data - thus from the caller/requester point of view it is a synchronous call by design (even though on the module's processing thread the request are processed in queued order asynchronously).
     - if there is no return value expected (not defined for the RequestBroker definition) we just wait till dispatcher evaluates the request in the registry.
   - from nim module - events are emited and the outgoing FFI thread context must take care of enqueueing them into the outgoing emitter thread.
     - in this case we don't check - in the source side - if any listener is registered or not, it is a fire and forget type of comm.
 - FFI context has a special purpose "contructor" and "destructor" available as exposed interface.
   - contstructor must create a new module thread context with processing and emitting threads, sets up incoming and outgoing async-channels.
   - each library/module utilizing this borker-ffi solution must define two request - one for creating the module owner object (possible with input arguments - defined as signature) with a single mandatory result type - the module object pointer.
   - There should be a - macro supported solution - interface where we exactly define a single class as type of the module owner instances. - this is cross checked with the mandatory broker definition = RequestBroker shall have a mandator name.
   - similarly a RequestBroker must be defined to destroy the module owner object.

### FFI language binding

To enable seemless integration with other modules (possible written in different languages) we must provide language specific stub code.
For this time we start with C++ (but later to be extended to rust/go/python).
- Such a stub code must represent similary approach on c++ side - in the sense of EventBroker objects and RequestBroker objects (corresponding to the nim defined api broker types).
- C++ side event object must enable registering listeners to an event. (but without the possiblity to `emit`).
  - such event listener interface must accept c++ lambda functions or any function that is valid for std::function approach.
- C++ side request object mainly a functor objects.
  - each member functor corresponds to a signature of the Nim side RequestBroker.
  - also defines a member type that corresponds to the return value type/structure of the original nim-side RequestBroker type. 
- C++ stub code can define the accessor to the broker-ffi exposed call interface (broker-name + buffer) for each RequestBroker
  - the exposed call interface must be able to return with a Result[succ, error] type (similar to std c++23 specified std::expected) where success brings the response broker-name and a buffer.
- For event's - each event objects support we expose a callback interface from the nim emitter thread (that carries event-name, and buffer). that callback must be able to dispatch among event object classes and their instances the emitted events.
- the key point is that we shall generate all these code but more importantly each event and request correspondin class must specify necessary encoder/decoder functions that can consume or create the buffered data (in CBOR format for now).
- as such in between from/to accessing the module call interface and emit callback we are able to marshall/unmarshall data from/to the buffer.
- the buffer must always be allocated by nim side (we expose a simple interface to allocate /allocateShared/ and free (destroyShared) buffers).
- The generated stub code must have a cover class that embeds all the events and requests types and instances - the overall state of that class will be the module constructor returned module or context ID. That way each event and request must also contain that ID (communication model = broker-name, moduleID, buffer).
  - this way caller thread can select the right context to push the request to, and outgoing emitting thread can also embed the module ID which is used to dispatch among receiving side of C++ module class's regisetered event listeners.

- important - but mostly from lib user point of view - that the event listeners are running in the nim-emitter thread context.

## Key design points - must haves

- FFI module contexts must be race condition protected and global and accessible from any thread.
  - FFI module context is selected by their unique ID - that is attached to each call
  - FFI c++ side class has the ownership over the module - by storing the module-context-id - and able to apply it for each requests and use it while decoding events from nim side. 
- Basic concept is to channel any event and request through a single tunnel {event/request-name, module-context-id, buffer}
  - where module-context-id is created with the module ctor and identifies the targeted module / or the source module within each call.

## concepts to be used
We will use chronos for asynchronous programming, AsyncChannel for inter-thread communication, 
chronicles for logging.
We will heavily depend on nim's macro capabilities, that will help us to generate code from simple definitions.

