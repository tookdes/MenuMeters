//
//  MenuMeterNetTopProcesses.m
//
//  Reader object for per-process network rates.
//  Uses one long-running nettop process in delta CSV mode.
//

#import "MenuMeterNetTopProcesses.h"
#import "MenuMeterNet.h"

NSString* const kNetProcessPIDKey            = @"pid";
NSString* const kNetProcessNameKey           = @"processName";
NSString* const kNetProcessBytesInPerSecKey  = @"bytesInPerSec";
NSString* const kNetProcessBytesOutPerSecKey = @"bytesOutPerSec";
NSString* const kNetTopProcessesUpdatedNotification = @"MenuMeterNetTopProcessesUpdated";

@implementation MenuMeterNetTopProcesses
{
    NSArray *processes;
    NSTask *task;
    NSPipe *pipe;
    NSMutableData *buffer;
    NSMutableArray *tempArray;
    BOOL headerHasTime;
    NSUInteger completedSamples;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(taskOutput:)
                                                     name:NSFileHandleReadCompletionNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopUpdateProcessList];
}

- (void)startUpdateProcessList {
    [self stopUpdateProcessList];

    processes = nil;
    tempArray = nil;
    buffer = [NSMutableData data];
    headerHasTime = NO;
    completedSamples = 0;

    task = [NSTask new];
    task.launchPath = @"/usr/bin/nettop";
    // -d reports per-sample deltas, so with -s 1 the byte deltas are B/s.
    // -L 0 keeps one CSV-producing process alive instead of forking a shell,
    // awk, cp and sleep every second.
    task.arguments = @[@"-n", @"-d", @"-P", @"-L", @"0", @"-s", @"1",
                       @"-x", @"-J", @"bytes_in,bytes_out"];
    pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    [[pipe fileHandleForReading] readInBackgroundAndNotifyForModes:@[NSRunLoopCommonModes]];

    @try {
        [task launch];
    } @catch (NSException *e) {
        NSLog(@"MenuMeterNetTopProcesses: launch failed: %@", e);
        task = nil;
        pipe = nil;
        buffer = nil;
    }
}

- (void)stopUpdateProcessList {
    if (task.running) {
        [task terminate];
    }
    task = nil;
    pipe = nil;
    buffer = nil;
    tempArray = nil;
    processes = nil;
}

- (void)taskOutput:(NSNotification *)n {
    NSFileHandle *fh = [n object];
    if (![[pipe fileHandleForReading] isEqualTo:fh]) return;

    NSData *d = [n userInfo][@"NSFileHandleNotificationDataItem"];
    if (![d length]) return;

    if (!buffer) buffer = [NSMutableData data];
    [buffer appendData:d];

    const uint8_t *bytes = buffer.bytes;
    NSUInteger length = buffer.length;
    NSUInteger lineStart = 0;
    for (NSUInteger i = 0; i < length; i++) {
        if (bytes[i] != '\n') continue;

        NSUInteger lineLength = i - lineStart;
        if (lineLength > 0 && bytes[i - 1] == '\r') lineLength--;
        NSData *lineData = [buffer subdataWithRange:NSMakeRange(lineStart, lineLength)];
        NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
        if (line) [self dealWithLine:line];
        lineStart = i + 1;
    }

    if (lineStart > 0) {
        [buffer replaceBytesInRange:NSMakeRange(0, lineStart) withBytes:NULL length:0];
    }
    [fh readInBackgroundAndNotifyForModes:@[NSRunLoopCommonModes]];
}

- (void)publishCurrentSample {
    if (!tempArray) return;

    [tempArray sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        unsigned long long at = [a[kNetProcessBytesInPerSecKey] unsignedLongLongValue] +
                                [a[kNetProcessBytesOutPerSecKey] unsignedLongLongValue];
        unsigned long long bt = [b[kNetProcessBytesInPerSecKey] unsignedLongLongValue] +
                                [b[kNetProcessBytesOutPerSecKey] unsignedLongLongValue];
        if (at > bt) return NSOrderedAscending;
        if (at < bt) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    if (tempArray.count > (NSUInteger)kNetProcessCountMax) {
        [tempArray removeObjectsInRange:NSMakeRange(kNetProcessCountMax,
                                                    tempArray.count - kNetProcessCountMax)];
    }
    processes = [tempArray copy];
    [[NSNotificationCenter defaultCenter] postNotificationName:kNetTopProcessesUpdatedNotification
                                                        object:self];
}

- (void)dealWithLine:(NSString *)line {
    NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) return;

    if ([trimmed containsString:@"bytes_in"] && [trimmed containsString:@"bytes_out"]) {
        // nettop -d uses the first logging frame as its cumulative baseline.
        // Only frames after that are interval deltas suitable for B/s display.
        if (tempArray) {
            completedSamples++;
            if (completedSamples > 1) {
                [self publishCurrentSample];
            }
        }
        tempArray = [NSMutableArray array];

        NSArray *header = [trimmed componentsSeparatedByString:@","];
        headerHasTime = (header.count > 0 &&
                         [[header[0] lowercaseString] isEqualToString:@"time"]);
        return;
    }

    if (!tempArray) return;

    NSMutableArray<NSString *> *parts = [[trimmed componentsSeparatedByString:@","] mutableCopy];
    while (parts.count && [parts.lastObject length] == 0) [parts removeLastObject];
    if (parts.count < 3) return;

    NSString *outString = [parts.lastObject stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    [parts removeLastObject];
    NSString *inString = [parts.lastObject stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    [parts removeLastObject];

    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    if (inString.length == 0 || outString.length == 0 ||
        [inString rangeOfCharacterFromSet:nonDigits].location != NSNotFound ||
        [outString rangeOfCharacterFromSet:nonDigits].location != NSNotFound) {
        return;
    }

    if (headerHasTime && parts.count > 1) {
        [parts removeObjectAtIndex:0];
    }
    NSString *nameAndPID = [[parts componentsJoinedByString:@","]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];

    NSRange dot = [nameAndPID rangeOfString:@"." options:NSBackwardsSearch];
    if (dot.location == NSNotFound || dot.location == 0 || NSMaxRange(dot) >= nameAndPID.length) return;
    NSString *pidString = [nameAndPID substringFromIndex:NSMaxRange(dot)];
    if ([pidString rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return;

    NSString *name = [nameAndPID substringToIndex:dot.location];
    if (!name.length) return;

    unsigned long long bytesIn = inString.unsignedLongLongValue;
    unsigned long long bytesOut = outString.unsignedLongLongValue;
    if (bytesIn + bytesOut < 1024) return;

    [tempArray addObject:@{
        kNetProcessPIDKey: pidString,
        kNetProcessNameKey: name,
        kNetProcessBytesInPerSecKey: @(bytesIn),
        kNetProcessBytesOutPerSecKey: @(bytesOut)
    }];
}

- (NSArray *)runningProcessesByNetUsage:(NSUInteger)maxItem {
    if (!processes) return @[];
    return [processes subarrayWithRange:NSMakeRange(0, MIN(maxItem, processes.count))];
}

@end
