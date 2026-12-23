#import "WQMCrashRecorder.h"
#import "WQMProjectLinks.h"

#import <dlfcn.h>
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <signal.h>
#import <stdatomic.h>
#import <string.h>
#import <sys/sysctl.h>
#import <sys/ucontext.h>
#import <unistd.h>

// The file a running process writes into. It exists, empty, for the whole run: a
// signal handler may not create files. An empty one means no crash.
static NSString *const kWQMCrashPending = @"crash-pending.txt";
static NSString *const kWQMCrashUnrecorded = @"crash-unrecorded.txt";   // taken, not in History yet
static NSString *const kWQMCrashLast = @"last-crash.txt";               // in History
static const NSUInteger kWQMCrashMaxReport = 256 * 1024;

static int gWQMCrashFD = -1;
static _Atomic int gWQMCrashWritten;          // 1 once a report is in the file
static NSUncaughtExceptionHandler *gWQMPreviousExceptionHandler;
static char gWQMCrashHeader[1024];            // preformatted: a signal handler can't format
static size_t gWQMCrashHeaderLength;

static const int kWQMCrashSignals[] = { SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP };
enum { kWQMCrashSignalCount = sizeof(kWQMCrashSignals) / sizeof(kWQMCrashSignals[0]) };
static struct sigaction gWQMPreviousActions[kWQMCrashSignalCount];

/// The text of a report file, or nil when it is missing or empty.
static NSString *WQMCrashReadReport(NSString *path)
{
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (![attributes[NSFileType] isEqual:NSFileTypeRegular] || !attributes.fileSize) return nil;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    NSData *data = [handle readDataOfLength:kWQMCrashMaxReport];
    [handle closeFile];
    if (!data.length) return nil;
    // A report cut off in the middle of a character is still worth showing.
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return text.length ? text : nil;
}

NSString *WQMCrashUnrecordedReport(NSString *directory)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *pending = [directory stringByAppendingPathComponent:kWQMCrashPending];
    NSString *unrecorded = [directory stringByAppendingPathComponent:kWQMCrashUnrecorded];
    NSString *fresh = WQMCrashReadReport(pending);
    if (fresh) {
        // The last run crashed: its report waits as the unrecorded one, in place of an older one.
        // If moving fails (for example disk full), keep `pending` intact so a later launch can retry.
        [fm removeItemAtPath:unrecorded error:nil];
        [fm moveItemAtPath:pending toPath:unrecorded error:nil];
        return fresh;
    }
    // A report an earlier launch took but ended before putting into History.
    return WQMCrashReadReport(unrecorded);
}

void WQMCrashMarkRecorded(NSString *directory)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *unrecorded = [directory stringByAppendingPathComponent:kWQMCrashUnrecorded];
    if (![fm fileExistsAtPath:unrecorded]) return;
    NSString *last = [directory stringByAppendingPathComponent:kWQMCrashLast];
    [fm removeItemAtPath:last error:nil];
    if (![fm moveItemAtPath:unrecorded toPath:last error:nil]) [fm removeItemAtPath:unrecorded error:nil];
}

NSString *WQMCrashSummaryLine(NSString *report)
{
    for (NSString *line in [report componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"Uncaught exception "] || [line hasPrefix:@"Crashed with "]) return line;
    }
    return nil;
}

static NSString *WQMCrashSysctl(const char *name)
{
    char value[128] = {0};
    size_t length = sizeof(value) - 1;
    if (sysctlbyname(name, value, &length, NULL, 0) != 0) return @"unknown";
    return [NSString stringWithUTF8String:value] ?: @"unknown";
}

NSString *WQMCrashDefaultHeader(void)
{
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *model = NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"] ?: WQMCrashSysctl("hw.machine");
    NSString *build = WQMCrashSysctl("kern.osversion");
#if TARGET_OS_SIMULATOR
    // There kern.osversion is the Mac's build; the iOS runtime's is in its SystemVersion.plist.
    NSString *runtimeRoot = NSProcessInfo.processInfo.environment[@"SIMULATOR_ROOT"];
    NSDictionary *runtime = runtimeRoot.length ? [NSDictionary dictionaryWithContentsOfFile:
        [runtimeRoot stringByAppendingPathComponent:@"System/Library/CoreServices/SystemVersion.plist"]] : nil;
    if ([runtime[@"ProductBuildVersion"] isKindOfClass:NSString.class]) build = runtime[@"ProductBuildVersion"];
#endif
    return [NSString stringWithFormat:WQM_APP_NAME @" %@ (%@)\niOS %ld.%ld.%ld (%@)\nDevice %@",
            info[@"CFBundleShortVersionString"] ?: @"?", info[@"CFBundleVersion"] ?: @"?",
            (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion, build, model];
}

#pragma mark - Writing from a signal handler

// Only write(2), plain memory and the signal context here: no malloc, no locks, no
// Objective-C. backtrace() is not async-signal-safe, so the registers are taken from
// the signal context instead of a symbolic stack.
static void WQMCrashWrite(const char *text)
{
    size_t left = strlen(text);
    while (left > 0) {
        ssize_t written = write(gWQMCrashFD, text, left);
        if (written <= 0) return;
        text += written;
        left -= (size_t)written;
    }
}

static void WQMCrashWriteHex(uintptr_t value)
{
    char buffer[2 + sizeof(uintptr_t) * 2 + 1];
    size_t at = sizeof(buffer) - 1;
    buffer[at] = 0;
    do {
        buffer[--at] = "0123456789abcdef"[value & 0xf];
        value >>= 4;
    } while (value && at > 2);
    buffer[--at] = 'x';
    buffer[--at] = '0';
    WQMCrashWrite(buffer + at);
}

static const char *WQMCrashSignalName(int signal)
{
    switch (signal) {
        case SIGABRT: return "SIGABRT";
        case SIGSEGV: return "SIGSEGV";
        case SIGBUS:  return "SIGBUS";
        case SIGILL:  return "SIGILL";
        case SIGFPE:  return "SIGFPE";
        case SIGTRAP: return "SIGTRAP";
        default:      return "signal";
    }
}

static void WQMCrashRestoreSignals(void)
{
    for (int index = 0; index < kWQMCrashSignalCount; index++) {
        sigaction(kWQMCrashSignals[index], &gWQMPreviousActions[index], NULL);
    }
}

static void WQMCrashSignal(int signal, siginfo_t *info, void *context)
{
    // An uncaught exception ends in abort(): its report is already there.
    if (gWQMCrashFD >= 0 && !atomic_exchange(&gWQMCrashWritten, 1)) {
        (void)write(gWQMCrashFD, gWQMCrashHeader, gWQMCrashHeaderLength);
        WQMCrashWrite("Crashed with ");
        WQMCrashWrite(WQMCrashSignalName(signal));
        if (info && (signal == SIGSEGV || signal == SIGBUS)) {
            WQMCrashWrite(" at address ");
            WQMCrashWriteHex((uintptr_t)info->si_addr);
        }
        WQMCrashWrite("\nRegisters of the crashed thread:\n");
        ucontext_t *state = context;
#if defined(__arm64__)
        if (state) {
            WQMCrashWrite("pc "); WQMCrashWriteHex((uintptr_t)state->uc_mcontext->__ss.__pc);
            WQMCrashWrite(" lr "); WQMCrashWriteHex((uintptr_t)state->uc_mcontext->__ss.__lr);
            WQMCrashWrite(" fp "); WQMCrashWriteHex((uintptr_t)state->uc_mcontext->__ss.__fp);
            WQMCrashWrite(" sp "); WQMCrashWriteHex((uintptr_t)state->uc_mcontext->__ss.__sp);
            WQMCrashWrite("\n");
        }
#elif defined(__x86_64__)
        if (state) {
            WQMCrashWrite("rip "); WQMCrashWriteHex((uintptr_t)state->uc_mcontext->__ss.__rip);
            WQMCrashWrite(" rbp "); WQMCrashWriteHex((uintptr_t)state->uc_mcontext->__ss.__rbp);
            WQMCrashWrite(" rsp "); WQMCrashWriteHex((uintptr_t)state->uc_mcontext->__ss.__rsp);
            WQMCrashWrite("\n");
        }
#endif
        fsync(gWQMCrashFD);
    }
    // The handlers from before (the default one ends the process and lets iOS write its
    // own report) take it from here.
    WQMCrashRestoreSignals();
    raise(signal);
}

#pragma mark - Uncaught exceptions

static void WQMCrashException(NSException *exception)
{
    if (gWQMCrashFD >= 0 && !atomic_exchange(&gWQMCrashWritten, 1)) {
        NSMutableString *report = [NSMutableString new];
        [report appendString:[[NSString alloc] initWithBytes:gWQMCrashHeader length:gWQMCrashHeaderLength
                                                    encoding:NSUTF8StringEncoding] ?: @""];
        // The name only: the reason is free text and can name an app or a file.
        [report appendFormat:@"Uncaught exception %@\n", exception.name];
        [report appendString:@"Stack where it was raised:\n"];
        for (NSString *frame in exception.callStackSymbols) [report appendFormat:@"%@\n", frame];
        NSData *data = [report dataUsingEncoding:NSUTF8StringEncoding];
        const char *bytes = data.bytes;
        size_t left = MIN(data.length, kWQMCrashMaxReport);
        while (left > 0) {
            ssize_t written = write(gWQMCrashFD, bytes, left);
            if (written <= 0) break;
            bytes += written;
            left -= (size_t)written;
        }
        fsync(gWQMCrashFD);
    }
    if (gWQMPreviousExceptionHandler) gWQMPreviousExceptionHandler(exception);
}

/// "Code loaded at 0x… (slide 0x…, WQManager)" for the image this code is in. Not image 0:
/// in LiveContainer that is the host, which loads WQManager afterwards.
static NSString *WQMCrashLoadedLine(void)
{
    const struct mach_header *base = _dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    NSString *name = nil;
    Dl_info image;
    if (dladdr((const void *)&WQMCrashInstall, &image) && image.dli_fbase) {
        for (uint32_t index = 0; index < _dyld_image_count(); index++) {
            if (_dyld_get_image_header(index) != image.dli_fbase) continue;
            base = _dyld_get_image_header(index);
            slide = _dyld_get_image_vmaddr_slide(index);
            // The file name only: the folder can say where the app is installed.
            if (image.dli_fname) name = @(image.dli_fname).lastPathComponent;
            break;
        }
    }
    return [NSString stringWithFormat:@"Code loaded at 0x%lx (slide 0x%lx%@)", (unsigned long)(uintptr_t)base,
            (unsigned long)slide, name.length ? [@", " stringByAppendingString:name] : @""];
}

void WQMCrashInstall(NSString *directory, NSString *header)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *pending = [directory stringByAppendingPathComponent:kWQMCrashPending];
        gWQMCrashFD = open(pending.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (gWQMCrashFD < 0) return;   // nowhere to write: every handler stays as it was
        // Where the app's code was loaded: with it, addresses can be matched to the build's dSYM.
        NSString *top = [NSString stringWithFormat:@"%@\n%@\n", header, WQMCrashLoadedLine()];
        const char *utf8 = top.UTF8String ?: "";
        gWQMCrashHeaderLength = MIN(strlen(utf8), sizeof(gWQMCrashHeader));
        memcpy(gWQMCrashHeader, utf8, gWQMCrashHeaderLength);
        gWQMPreviousExceptionHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(WQMCrashException);
        // Its own stack, so running out of stack can be reported as well, but only on the
        // thread that installs (the main one): an alternate stack is per thread, and on
        // any other thread such a crash ends without a report.
        static char alternate[64 * 1024];
        stack_t stack = { .ss_sp = alternate, .ss_size = sizeof(alternate), .ss_flags = 0 };
        sigaltstack(&stack, NULL);
        struct sigaction action;
        memset(&action, 0, sizeof(action));
        action.sa_sigaction = WQMCrashSignal;
        action.sa_flags = SA_SIGINFO | SA_ONSTACK;
        sigemptyset(&action.sa_mask);
        for (int index = 0; index < kWQMCrashSignalCount; index++) {
            sigaction(kWQMCrashSignals[index], &action, &gWQMPreviousActions[index]);
        }
    });
}
