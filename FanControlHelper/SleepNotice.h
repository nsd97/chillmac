// The part of Apple's IOPMLibPrivate.h that the helper needs. IOKit exports these functions, but the SDK has no
// header for them. https://github.com/apple-oss-distributions/IOKitUser/blob/main/pwr_mgt.subproj/IOPMLibPrivate.h

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOReturn.h>
#include <dispatch/dispatch.h>

typedef const struct __IOPMConnection *IOPMConnection;
typedef void (*IOPMEventHandlerType)(void *param, IOPMConnection connection, uint32_t token, uint32_t capabilities);

static const uint32_t kIOPMCapabilityCPU = 0x1;

IOReturn IOPMConnectionCreate(CFStringRef myName, uint32_t interests, IOPMConnection *newConnection);
IOReturn IOPMConnectionSetNotification(IOPMConnection myConnection, void *param, IOPMEventHandlerType handler);
void IOPMConnectionSetDispatchQueue(IOPMConnection myConnection, dispatch_queue_t myQueue);
IOReturn IOPMConnectionAcknowledgeEvent(IOPMConnection connect, uint32_t token);
