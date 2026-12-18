#import "../../PowerFlow/IOReportWrapper.m"
#import "../../PowerFlow/SMC.h"
#include <assert.h>
#include <stdio.h>
// Explicit --live-load runs three short workers between two baseline intervals.
// Background work on the machine may make the comparison inconclusive.
static int checkCPULoad(void) {
    double mean[3] = {0};
    dispatch_group_t workers = dispatch_group_create();
    [IOReportWrapper fetchIOReportData];
    for (int phase = 0; phase < 3; phase++) {
        if (phase == 1) {
            const double stop = monotonicSeconds() + 4;
            for (int worker = 0; worker < 3; worker++) {
                dispatch_group_async(workers, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    volatile double v = 1;
                    while (monotonicSeconds() < stop) {
                        for (int i = 0; i < 12000; i++) v = sqrt(v + 3);
                    }
                });
            }
        }
        int count = 0;
        for (int i = 0; i < 4; i++) {
            [NSThread sleepForTimeInterval:1];
            IOReportData sample = [IOReportWrapper fetchIOReportData];
            if (sample.powerAvailabilityMask & MPFPowerCPU) {
                mean[phase] += sample.cpuPower;
                count++;
            }
        }
        if (phase == 1) dispatch_group_wait(workers, DISPATCH_TIME_FOREVER);
        if (!count) {
            fprintf(stderr, "No CPU counter updates during phase %d.\n", phase);
            return 2;
        }
        mean[phase] /= count;
        printf("phase=%d CPU=%.2f W (%d/4 windows)\n", phase, mean[phase], count);
    }
    if (mean[1] <= MAX(mean[0], mean[2])) {
        fputs("Inconclusive CPU response. Retry on an idle Mac.\n", stderr);
        return 2;
    }
    puts("PASS: CPU power rose under load and fell after it ended.");
    return 0;
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc == 2 && !strcmp(argv[1], "--live-load")) return checkCPULoad();
    io_connect_t connection = SMCOpen();
    int validCount = 0;
    double cadence = 2.0;
    const char *configured = getenv("MPF_LIVE_INTERVAL");
    if (configured && atof(configured) >= 0.1) cadence = atof(configured);
    for (int i = 0; i < 6; i++) {
        double start = NSProcessInfo.processInfo.systemUptime;
        IOReportData sample = [IOReportWrapper fetchIOReportDataWithSMC:connection];
        double duration = NSProcessInfo.processInfo.systemUptime - start;
        const char *cpuSource = sample.cpuUsesCLPC ? "CLPC"
            : (sample.powerAvailabilityMask & MPFPowerCPU) ? "model" : "unavailable";
        printf("frame=%d status=%d interval=%.4f call=%.4f mask=%llu cpu=%.4f source=%s cpuWindow=%.4f gpu=%.4f temp=%.2f fans=%d,%d\n",
               i, sample.sampleStatus, sample.sampleDuration, duration,
               (unsigned long long)sample.powerAvailabilityMask, sample.cpuPower, cpuSource,
               sample.cpuWindowEnd - sample.cpuWindowStart, sample.gpuPower,
               sample.cpuTemp, sample.fanRPM, sample.fan2RPM);
        if (sample.powerAvailabilityMask & MPFPowerCPU) {
            assert(sample.cpuWindowEnd > sample.cpuWindowStart && sample.cpuWindowEnd <= sample.sampleEndTime);
            assert(isfinite(sample.cpuPower) && sample.cpuPower >= 0);
        }
        if (i == 0) assert(sample.sampleStatus == MPFSampleBaseline || sample.sampleStatus == MPFSampleUnavailable);
        if (sample.hasValidEnergySample) {
            validCount++;
            assert(sample.sampleDuration >= cadence * 0.9);
            assert(sample.sampleEndTime >= sample.sampleStartTime);
        }
        if (i < 5) [NSThread sleepForTimeInterval:cadence];
    }
    [IOReportWrapper resetSamplingBaseline];
    IOReportData reset = [IOReportWrapper fetchIOReportDataWithSMC:connection];
    assert(!reset.hasValidEnergySample);
    if (connection != 0) SMCClose(connection);
    printf("LIVE: %d usable continuous frames; explicit reset status=%d\n", validCount, reset.sampleStatus);
    if (validCount == 0) { fputs("No live IOReport frames available; capability not verified.\n", stderr); return 2; }
} return 0; }
