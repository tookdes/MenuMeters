//
//  MenuMeterCPUTopProcesses.mm
//
// 	Reader object for top CPU hogging process list
//
//  Copyright (c) 2018 Hofi
//
// 	This file is part of MenuMeters.
//
// 	MenuMeters is free software; you can redistribute it and/or modify
// 	it under the terms of the GNU General Public License version 2 as
//  published by the Free Software Foundation.
//
// 	MenuMeters is distributed in the hope that it will be useful,
// 	but WITHOUT ANY WARRANTY; without even the implied warranty of
// 	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// 	GNU General Public License for more details.
//
// 	You should have received a copy of the GNU General Public License
// 	along with MenuMeters; if not, write to the Free Software
// 	Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
//

#import "MenuMeterCPUTopProcesses.h"
#import "MenuMeterCPU.h"


///////////////////////////////////////////////////////////////
//
//    Process info item key strings
//
///////////////////////////////////////////////////////////////

NSString* const kProcessListItemPIDKey           = @"processID";
NSString* const kProcessListItemProcessNameKey   = @"processName";
NSString* const kProcessListItemProcessPathKey   = @"processPath";
NSString* const kProcessListItemUserIDKey        = @"userID";
NSString* const kProcessListItemUserNameKey      = @"userName";
NSString* const kProcessListItemCPUKey           = @"cpuPercent";

///////////////////////////////////////////////////////////////
//
//    Private categories
//
///////////////////////////////////////////////////////////////


///////////////////////////////////////////////////////////////
//
//	init/dealloc
//
///////////////////////////////////////////////////////////////

@implementation MenuMeterCPUTopProcesses
{
    NSArray*processes;
    NSTask*task;
    NSPipe*pipe;
    NSMutableData*buffer;
    int parseState; //0 is before the first PID, COMMAND ... ; 1 is just after it saw PID, ...
    NSMutableArray*tempArray;
}
    
-(instancetype)init
{
    self=[super init];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(taskOutput:)
                                                 name:NSFileHandleReadCompletionNotification
                                               object:nil];
    return self;
}
-(void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopUpdateProcessList];
}
-(void)taskOutput:(NSNotification*)n
{
    NSFileHandle*fh=[n object];
    if(![[pipe fileHandleForReading] isEqualTo: fh]){
        return;
    }
    NSData*d=[n userInfo][@"NSFileHandleNotificationDataItem"];
    if([d length]){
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
}
    
- (void)startUpdateProcessList {
    [self stopUpdateProcessList];
    parseState=0;
    buffer=[NSMutableData data];
    task = [NSTask new];
    task.launchPath = @"/usr/bin/top";
    task.arguments =[[NSString stringWithFormat:@"-s 1 -l 0 -stats pid,cpu,uid,user,command -o cpu -n %@",  @(kCPUrocessCountMax)] componentsSeparatedByString:@" "];
    
    pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    [[pipe fileHandleForReading] readInBackgroundAndNotifyForModes:@[NSRunLoopCommonModes]];
    @try {
        [task launch];
    } @catch (NSException *exception) {
        task = nil;
        pipe = nil;
        buffer = nil;
    }
} // startUpdateProcessList

- (void)stopUpdateProcessList {
    if(task.running){
        [task terminate];
    }
    task=nil;
    pipe=nil;
    buffer=nil;
} // stopUpdateProcessList
    
- (NSArray *)runningProcessesByCPUUsage:(NSUInteger)maxItem
{
    return [processes subarrayWithRange:NSMakeRange(0,MIN(maxItem,processes.count))];
}
-(void)dealWithLine:(NSString*)s
{
    if(parseState==0){
        if([s hasPrefix:@"PID"]){
            parseState=1;
            tempArray=[NSMutableArray array];
        }
        return;
    }
    if([s hasPrefix:@"Processes:"]){
        parseState=0;
        // one sample completed
        processes=tempArray;
        return;
    }
    
    NSArray*a=[s componentsSeparatedByString:@" "];
    NSMutableArray*x=[NSMutableArray array];
    for(NSString*i in a){
        if(![i isEqualToString:@""]){
            [x addObject:i];
        }
    }
    if(x.count<5){
        return;
    }
    NSArray*commandName=[x subarrayWithRange:NSMakeRange(4,x.count-4)];
    NSDictionary* entry = @{ kProcessListItemPIDKey:x[0],
                             kProcessListItemCPUKey:x[1],
                             kProcessListItemUserIDKey:x[2],
                             kProcessListItemUserNameKey:x[3],
                             kProcessListItemProcessNameKey:[self normalizedCommand:[commandName componentsJoinedByString:@" "]]
                             };
    [tempArray addObject:entry];
}




- (NSString *)normalizedCommand:(NSString *)name
{
    NSString* result = name;
    
    // remove leading/trailing whitespaces
    result = [result stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    
    // remove login shell prefixes
    for (int i = 0; i < 2 && [result hasPrefix:@"-"]; ++i) {
        result = [result substringFromIndex:1];
    }
    
    // continue other clean up here
    
    return result;
    
} // normalizedCommand:

    
@end
