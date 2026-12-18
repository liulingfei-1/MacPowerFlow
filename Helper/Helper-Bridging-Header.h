#import "../Shared/PrivilegedMetricsXPCProtocol.h"
#import "../PowerFlow/SMC.h"
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <IOKit/IOMessage.h>

enum {
    MPFCanSleep = kIOMessageCanSystemSleep,
    MPFWillSleep = kIOMessageSystemWillSleep,
    MPFDidWake = kIOMessageSystemHasPoweredOn
};
