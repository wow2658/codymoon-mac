#!/bin/bash
# CodyMoon · macOS local preferences, independent of the streaming client.
set -u -o pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
if [[ "$(uname -s)" != Darwin || $EUID -eq 0 || -z "${HOME:-}" ]]; then
  echo "Mac의 일반 사용자로 실행하세요." >&2
  exit 1
fi
if [[ $# == 0 ]]; then echo "설정 항목을 선택하세요." >&2; exit 2; fi
for mode in "$@"; do
  case "$mode" in
    scroll|language|keys-default|keys-swap|korean) ;;
    status|restore|gureum) [[ $# == 1 ]] || exit 2 ;;
    *) echo "알 수 없는 항목이에요." >&2; exit 2 ;;
  esac
done
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
  echo "Mac에 Xcode 또는 Command Line Tools가 준비돼 있어야 해요." >&2
  exit 1
fi
workspace=$(mktemp -d "${TMPDIR:-/tmp}/codymoon-local.XXXXXXXX") || exit 1
trap '/bin/rm -rf -- "${workspace:?}"' EXIT
tool="$workspace/settings"
cat > "$workspace/settings.m" <<'CODYMOON_OBJC'
// Current user only. Compile with the Apple SDK in the temporary build directory.
#import <Foundation/Foundation.h>
#import <Carbon/Carbon.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

static NSString *const Keys = @"AppleSymbolicHotKeys";
static NSString *const Lang = @"AppleLanguages";
static NSString *const Scroll = @"com.apple.swipescrolldirection";
static NSString *const AppleKorean = @"com.apple.inputmethod.Korean.2SetKorean";
static NSString *const Gureum = @"org.youknowone.inputmethod.Gureum.han2";
static NSString *folder;
static NSFileManager *fm;
static void say(NSString *s) { puts(s.UTF8String); }
static BOOL error(NSString *s) { fprintf(stderr, "%s\n", s.UTF8String); return NO; }

static CFStringRef domain(NSString *key) {
    return [key isEqual:Keys] ? CFSTR("com.apple.symbolichotkeys") : kCFPreferencesAnyApplication;
}
static id readSetting(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key, domain(key),
                                                    kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
}
static BOOL managed(NSString *key) {
    CFStringRef cfKey = (__bridge CFStringRef)key;
    return CFPreferencesAppValueIsForced(cfKey, kCFPreferencesCurrentApplication) ||
           CFPreferencesAppValueIsForced(cfKey, domain(key));
}
static BOOL writeSetting(NSString *key, id obj) {
    if (managed(key)) return error(@"관리자가 고정한 설정이라 바꿀 수 없어요.");
    if ([key isEqual:Lang] && [obj isKindOfClass:NSArray.class] && [obj count]) {
        // Commit the global list from a separate, short-lived preferences process.
        NSMutableArray *args = [@[@"write",@"-g",Lang,@"-array"] mutableCopy];
        for (id language in obj) {
            if (![language isKindOfClass:NSString.class] || [language hasPrefix:@"-"]) return NO;
            [args addObject:language];
        }
        NSTask *writer = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/defaults" arguments:args];
        [writer waitUntilExit];
        if (writer.terminationStatus) return error(@"메뉴 언어를 저장하지 못했어요.");
        CFPreferencesSynchronize(domain(key),kCFPreferencesCurrentUser,kCFPreferencesAnyHost);
        return [obj isEqual:readSetting(key)] || error(@"메뉴 언어를 확인할 수 없어요.");
    }
    CFPreferencesSetValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)obj,
                          domain(key), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!CFPreferencesSynchronize(domain(key), kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        return error(@"설정을 저장하지 못했어요. 관리 정책과 권한을 확인하세요.");
    id now = readSetting(key);
    if (obj ? ![obj isEqual:now] : now != nil) return error(@"저장한 값이 일치하지 않아요.");
    return YES;
}
// Save only touched settings. Missing keys stay absent on restore.
static NSString *snapshot(NSString *name) {
    return [folder stringByAppendingPathComponent:[name stringByAppendingString:@".plist"]];
}
static BOOL save(NSString *name, NSDictionary *data) {
    return [data writeToFile:snapshot(name) atomically:YES] || error(@"이전 값을 보관하지 못해 중단했어요.");
}
static BOOL forget(NSString *name) {
    return [fm removeItemAtPath:snapshot(name) error:nil] || error(@"복원 기록을 정리하지 못했어요.");
}
static NSDictionary *keyPair(NSDictionary *all) {
    NSMutableDictionary *pair = [NSMutableDictionary dictionary];
    for (NSString *s in @[@"60", @"64"]) if (all[s]) pair[s] = all[s];
    return pair;
}
static NSDictionary *shortcut(int mask) {
    return @{@"enabled":@YES, @"value":@{@"type":@"standard",@"parameters":@[@32,@49,@(mask)]}};
}
static NSArray *params(id record) {
    if (![record isKindOfClass:NSDictionary.class] || ![record[@"enabled"] boolValue]) return nil;
    id v = record[@"value"];
    id a = [v isKindOfClass:NSDictionary.class] ? v[@"parameters"] : nil;
    return [a isKindOfClass:NSArray.class] && [a count] == 3 ? a : nil;
}
static BOOL hasConflict(NSDictionary *all, NSDictionary *next) {
    for (NSString *k in all) {
        if ([k isEqual:@"60"] || [k isEqual:@"64"]) continue;
        NSArray *p = params(all[k]);
        if (!p) continue;
        for (NSString *idx in next) {
            NSArray *q = params(next[idx]);
            if (q && [p[1] isEqual:q[1]] && [p[2] isEqual:q[2]]) return YES;
        }
    }
    return NO;
}
static NSString *hotkeyDescription(id entry, NSString *fallback) {
    if (!entry) return [@"기본값 예상 " stringByAppendingString:fallback];
    NSArray *p = params(entry);
    if (!p) return @"꺼짐 또는 사용자 설정";
    int mask = [p[2] intValue];
    if ([p[1] intValue] != 49 || (mask & ~0x1e0000)) return @"다른 단축키 (키보드 설정에서 확인)";
    return [NSString stringWithFormat:@"%@%@%@%@Space",mask&262144?@"⌃ ":@"",mask&524288?@"⌥ ":@"",
            mask&131072?@"⇧ ":@"",mask&1048576?@"⌘ ":@""];
}
static BOOL changePref(NSString *key, BOOL undo, BOOL swap) {
    BOOL keys = [key isEqual:Keys];
    NSString *label = keys ? @"단축키" : [key isEqual:Lang] ? @"메뉴 언어" : @"스크롤";
    BOOL hasRecord = [fm fileExistsAtPath:snapshot(key)];
    if (undo && !hasRecord) return YES;
    if (managed(key)) return error([label stringByAppendingString:@" · 관리자가 고정해서 건너뛰었어요."]);
    id current = readSetting(key);
    if ((keys && current && ![current isKindOfClass:NSDictionary.class]) ||
        ([key isEqual:Lang] && current && ![current isKindOfClass:NSArray.class]) ||
        ([key isEqual:Scroll] && current && ![current isKindOfClass:NSNumber.class]))
        return error(@"예상과 다른 설정 형식이라 원래 값을 유지했어요.");
    id before = keys ? keyPair(current) : current;
    NSDictionary *record = [NSDictionary dictionaryWithContentsOfFile:snapshot(key)];
    if (hasRecord && !record[@"after"]) return error(@"이전 값 기록을 확인할 수 없어요.");
    id original = hasRecord ? record[@"before"] : before;
    if (hasRecord && ![record[@"after"] isEqual:before]) {
        if (undo && (before == original || [before isEqual:original])) return forget(key);
        return error([label stringByAppendingString:@" · 적용 후 다른 변경이 있어 덮어쓰지 않았어요."]);
    }
    id next;
    if (undo) next = original;
    else if (keys) next = @{@"60":shortcut(swap ? 1048576 : 262144), @"64":shortcut(swap ? 262144 : 1048576)};
    else if ([key isEqual:Scroll]) next = @NO;
    else {
        NSMutableArray *languages = [NSMutableArray arrayWithObject:@"ko-KR"];
        for (NSString *s in (current ?: [NSLocale preferredLanguages])) {
            if (![s isKindOfClass:NSString.class]) return error(@"언어 목록을 읽지 못했어요.");
            if (![[s componentsSeparatedByString:@"-"].firstObject.lowercaseString isEqual:@"ko"])
                [languages addObject:s];
        }
        next = languages;
    }
    if (before == next || [before isEqual:next]) {
        say([label stringByAppendingString:@" · 이미 원하는 설정이에요."]);
        return !undo || forget(key);
    }
    id value = next;
    if (keys) {
        if (![next isKindOfClass:NSDictionary.class]) return error(@"단축키 기록을 읽지 못했어요.");
        NSMutableDictionary *all = [current mutableCopy] ?: [NSMutableDictionary dictionary];
        for (NSString *idx in @[@"60", @"64"]) all[idx] = next[idx];
        if (hasConflict(all, next)) return error(@"다른 시스템 단축키와 겹쳐서 두 단축키를 유지했어요.");
        value = !all.count && undo && [record[@"missing"] boolValue] ? nil : all;
    }
    if (!undo) {
        NSMutableDictionary *log = [@{@"after":next,@"missing":hasRecord ? record[@"missing"] : @(!current)} mutableCopy];
        log[@"before"] = original;
        if (!save(key,log)) return NO;
    }
    if (!writeSetting(key,value)) {
        if (!undo && (current == readSetting(key) || [current isEqual:readSetting(key)])) {
            if (hasRecord) save(key,record); else forget(key);
        }
        return NO;
    }
    say([label stringByAppendingString:undo ? @" · 이전 값으로 복원했어요." : @" · 설정을 저장했어요."]);
    return !undo || forget(key);
}

static id property(TISInputSourceRef src, CFStringRef key) {
    return src ? (__bridge id)TISGetInputSourceProperty(src,key) : nil;
}
static id inputSource(NSString *identifier) {
    NSArray *sources = CFBridgingRelease(TISCreateInputSourceList(NULL,true));
    for (id obj in sources) {
        TISInputSourceRef src = (__bridge TISInputSourceRef)obj;
        NSString *sid = property(src,kTISPropertyInputSourceID);
        NSString *mode = property(src,kTISPropertyInputModeID);
        if ([sid isEqual:identifier] || [mode isEqual:identifier]) return obj;
    }
    return nil;
}
static BOOL enabled(id input) {
    return [property((__bridge TISInputSourceRef)input,kTISPropertyInputSourceIsEnabled) boolValue];
}
static id parentOf(id mode) {
    if (!mode) return nil;
    NSString *bundle = property((__bridge TISInputSourceRef)mode,kTISPropertyBundleID);
    if (!bundle) return nil;
    NSArray *all = CFBridgingRelease(TISCreateInputSourceList(NULL,true));
    for (id obj in all) {
        TISInputSourceRef s = (__bridge TISInputSourceRef)obj;
        if ([property(s,kTISPropertyBundleID) isEqual:bundle] &&
            [property(s,kTISPropertyInputSourceType) isEqual:(__bridge NSString *)kTISTypeKeyboardInputMethodModeEnabled]) return obj;
    }
    return nil;
}
static BOOL usable(id obj) {
    id parent = parentOf(obj);
    return enabled(obj) && (!parent || enabled(parent));
}
static BOOL otherActiveModes(id mode) {
    NSString *bundle = property((__bridge TISInputSourceRef)mode,kTISPropertyBundleID);
    NSArray *active = CFBridgingRelease(TISCreateInputSourceList(NULL,false));
    for (id obj in active) {
        TISInputSourceRef s = (__bridge TISInputSourceRef)obj;
        if (![property(s,kTISPropertyBundleID) isEqual:bundle] || !property(s,kTISPropertyInputModeID)) continue;
        if (![property(s,kTISPropertyInputSourceID) isEqual:property((__bridge TISInputSourceRef)mode,kTISPropertyInputSourceID)]) return YES;
    }
    return NO;
}
static BOOL changeInput(NSString *identifier, BOOL undo) {
    BOOL apple = [identifier isEqual:AppleKorean];
    NSString *label = apple ? @"기본 두벌식" : @"구름 두벌식";
    BOOL saved = [fm fileExistsAtPath:snapshot(identifier)];
    if (undo && !saved) return YES;
    id src = inputSource(identifier);
    if (!src && undo) return forget(identifier);
    if (!src) return error([label stringByAppendingString:@" · 목록에 없어요. 다시 로그인한 뒤 시스템 설정 → 키보드 → 텍스트 입력 → 편집에서 확인하세요."]);
    id parent = parentOf(src);
    BOOL hadParent = saved ? [[NSDictionary dictionaryWithContentsOfFile:snapshot(identifier)][@"parent"] boolValue] : enabled(parent);
    if ((!undo && usable(src)) || (undo && !usable(src) && (hadParent || !enabled(parent)))) {
        say([label stringByAppendingString:undo ? @" · 이미 꺼져 있어요." : @" · 이미 추가돼 있어요."]);
        return !undo || forget(identifier);
    }
    if (CFPreferencesAppValueIsForced(CFSTR("AppleEnabledInputSources"),CFSTR("com.apple.HIToolbox")))
        return error(@"관리자가 입력 소스를 고정해 건너뛰었어요.");
    if (undo) {
        id selected = CFBridgingRelease(TISCopyCurrentKeyboardInputSource());
        if ([selected isEqual:src]) return error(@"지금 사용하는 입력기예요. 영어로 전환한 뒤 복원 명령을 다시 실행하세요.");
    } else {
        if (!saved && !save(identifier,@{@"added":@YES,@"parent":@(hadParent)})) return NO;
        if (parent && !enabled(parent)) {
            OSStatus result = TISEnableInputSource((__bridge TISInputSourceRef)parent);
            if (result != noErr) return error(@"입력기를 켜지 못했어요. 시스템 설정 → 키보드에서 확인하세요.");
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
        }
    }
    TISInputSourceRef ref = (__bridge TISInputSourceRef)src;
    OSStatus status = undo ? (enabled(src) ? TISDisableInputSource(ref) : noErr) : (enabled(src) ? noErr : TISEnableInputSource(ref));
    if (undo && status == noErr && parent && !hadParent && enabled(parent) && !otherActiveModes(src))
        status = TISDisableInputSource((__bridge TISInputSourceRef)parent);
    if (status != noErr) {
        return error([NSString stringWithFormat:@"%@ · 변경하지 못했어요 (%d). 시스템 설정 → 키보드 → 텍스트 입력 → 편집에서 확인하세요.",label,(int)status]);
    }
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.45]];
    CFPreferencesAppSynchronize(CFSTR("com.apple.HIToolbox"));
    say([label stringByAppendingString:undo ? @" · 자판 해제를 요청했어요." : @" · 입력 소스 추가를 요청했어요."]);
    return !undo || forget(identifier);
}
static NSString *inputState(NSString *sid) {
    id obj = inputSource(sid);
    return obj ? (usable(obj) ? @"추가됨" : @"미사용") : @"목록에 없음";
}
static void showStatus(void) {
    NSDictionary *all = readSetting(Keys);
    if (![all isKindOfClass:NSDictionary.class]) all = @{};
    id scroll = readSetting(Scroll);
    say([NSString stringWithFormat:@"메뉴 언어  %@\n스크롤  %@\n기본 두벌식  %@\n구름 두벌식  %@\n이전 입력 소스  %@\nSpotlight  %@",
         [NSLocale preferredLanguages].firstObject,scroll ? ([scroll boolValue] ? @"자연스러운 스크롤" : @"Windows 방식") : @"시스템 기본값",
         inputState(AppleKorean),inputState(Gureum),hotkeyDescription(all[@"60"],@"⌃ Space"),hotkeyDescription(all[@"64"],@"⌘ Space")]);
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) return 2;
        NSString *action = @(argv[1]);
        if ([action isEqual:@"status"]) { showStatus(); return 0; }
        if ([action isEqual:@"register"] && argc == 3) {
            if (inputSource(Gureum)) return 0;
            NSURL *bundle = [NSURL fileURLWithPath:@(argv[2]) isDirectory:YES];
            OSStatus result = TISRegisterInputSource((__bridge CFURLRef)bundle);
            if (result) fprintf(stderr,"구름 등록 응답 %d · 다시 로그인해야 할 수 있어요.\n",(int)result);
            return 0; // The next invocation verifies the actual registered input mode.
        }
        if ([action isEqual:@"check-input"] && argc == 3) {
            BOOL ok = usable(inputSource([@(argv[2]) isEqual:@"korean"] ? AppleKorean : Gureum));
            if (!ok) error(@"입력 소스가 아직 활성화되지 않았어요. 다시 로그인하고 키보드 설정을 확인하세요.");
            return ok ? 0 : 1;
        }
        fm = [NSFileManager defaultManager];
        folder = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/CodyMoon Mac Setup"];
        if (![fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil]) return 1;
        int lock = open([[folder stringByAppendingPathComponent:@"settings.lock"] fileSystemRepresentation],O_RDWR|O_CREAT|O_NOFOLLOW,0600);
        if (lock < 0 || flock(lock, LOCK_EX|LOCK_NB)) { error(@"설정 기록을 사용할 수 없어요. 다른 설정 명령이 끝난 뒤 다시 시도하세요."); return 1; }
        BOOL ok = NO;
        if ([action isEqual:@"remember-gureum"]) {
            id prev = inputSource(Gureum);
            ok = usable(prev) || [fm fileExistsAtPath:snapshot(Gureum)] ||
                save(Gureum,@{@"added":@YES,@"parent":@(enabled(parentOf(prev)))});
        } else if ([action isEqual:@"restore-input"]) {
            ok = YES;
            for (NSString *sid in @[Gureum,AppleKorean]) if (!changeInput(sid,YES)) ok=NO;
        } else if ([action isEqual:@"restore"]) {
            ok = YES;
            for (NSString *key in @[Keys,Scroll,Lang]) if (!changePref(key,YES,NO)) ok=NO;
        } else if ([action isEqual:@"language"]) ok=changePref(Lang,NO,NO);
        else if ([action isEqual:@"scroll"]) ok=changePref(Scroll,NO,NO);
        else if ([action isEqual:@"keys-swap"] || [action isEqual:@"keys-default"]) ok=changePref(Keys,NO,[action isEqual:@"keys-swap"]);
        else if ([action isEqual:@"korean"] || [action isEqual:@"gureum"]) ok=changeInput([action isEqual:@"korean"]?AppleKorean:Gureum,NO);
        close(lock);
        return ok ? 0 : 1;
    }
}
CODYMOON_OBJC
xcrun --sdk macosx clang -fobjc-arc -framework Carbon -framework Foundation -o "$tool" "$workspace/settings.m" || exit 1

prepare_gureum() {
  local mode="${1:-}" user_dir="$HOME/Library/Input Methods" app="" path
  local tmp pkg hash stage="" source dest new=0
  local url="https://github.com/gureum/gureum/releases/download/1.13.2/Gureum-1.13.2.pkg"
  local expected="eadbc2904e54885eea08f7c410e2adeec4caf8463c1321706cb3d1a3e42612d1"
  local requirement='anchor apple generic and identifier "org.youknowone.inputmethod.Gureum" and certificate leaf[subject.OU] = "9384JEL3M9"'
  GUREUM_APP=""
  if [[ $# -gt 1 || ( -n "$mode" && "$mode" != check-only ) ]]; then
    echo "지원하지 않는 구름 준비 옵션이에요." >&2
    return 1
  fi

  # 기존 입력기는 확인만 하고 교체하지 않아요.
  if [[ "$mode" != check-only ]]; then
    for path in "$user_dir/Gureum.app" "/Library/Input Methods/Gureum.app"; do
      if [[ -e "$path" || -L "$path" ]]; then
        app="$path"
        break
      fi
    done
  fi
  if [[ -z "$app" ]]; then
    new=1
    tmp=$(/usr/bin/mktemp -d "$workspace/gureum.XXXXXXXX") || return 1
    pkg="$tmp/Gureum-1.13.2.pkg"
    echo "구름 입력기 1.13.2 공식 배포본을 확인해요."
    if ! /usr/bin/curl --fail --silent --show-error --location --retry 2 \
        --connect-timeout 15 --max-time 120 --proto '=https' --proto-redir '=https' \
        --output "$pkg" "$url"; then
      echo "구름을 받지 못했어요. 인터넷 연결을 확인하세요." >&2
      return 1
    fi
    hash=$(/usr/bin/shasum -a 256 "$pkg") || return 1
    if [[ "${hash%% *}" != "$expected" ]]; then
      echo "공식 배포본과 파일 해시가 달라 구름 설치를 중단했어요." >&2
      return 1
    fi
    if ! /usr/sbin/pkgutil --check-signature "$pkg" >/dev/null ||
       ! /usr/sbin/spctl --assess --type install "$pkg"; then
      echo "구름 패키지가 서명 또는 macOS 보안 검사를 통과하지 못해 중단했어요." >&2
      return 1
    fi
    # 패키지의 설치 스크립트는 실행하지 않고 입력기 앱만 찾아요.
    if ! /usr/sbin/pkgutil --expand-full "$pkg" "$tmp/unpacked" ||
       ! /usr/bin/find "$tmp/unpacked" -type d -name Gureum.app -prune -print0 > "$tmp/apps"; then
      echo "구름 패키지 내용을 확인하지 못했어요." >&2
      return 1
    fi
    while IFS= read -r -d '' path; do
      if [[ -n "$app" ]]; then
        echo "구름 패키지에서 앱이 여러 개 발견돼 중단했어요." >&2
        return 1
      fi
      app="$path"
    done < "$tmp/apps"
  fi

  # 원본과 최종 설치본 모두 개발팀, 앱 ID, 무결성과 실행 허용 여부를 검사해요.
  while :; do
    if [[ ! -d "$app" || -L "$app" ]] ||
       ! /usr/bin/codesign --verify --deep --strict -R="$requirement" "$app" ||
       ! /usr/sbin/spctl --assess --type execute "$app"; then
      echo "구름 앱을 확인할 수 없거나 macOS에서 실행을 허용하지 않아 등록을 중단했어요." >&2
      return 1
    fi
    if [[ "$mode" == check-only ]]; then
      echo "구름 배포본과 앱 검사를 마쳤어요. 설치는 생략했어요."
      return 0
    fi
    if [[ "$new" == 0 ]]; then
      GUREUM_APP="$app"
      return 0
    fi

    # 같은 디스크에서 검증된 앱만 옮기고, 도중에 생긴 기존 앱도 보존해요.
    if [[ -L "$HOME/Library" || -L "$user_dir" || ! -O "$HOME/Library" ]] ||
       ! /bin/mkdir -p "$user_dir" || [[ ! -O "$user_dir" || ! -w "$user_dir" ]]; then
      echo "이 계정의 입력기 폴더를 사용할 수 없어 설치를 중단했어요." >&2
      return 1
    fi
    stage=$(/usr/bin/mktemp -d "$HOME/Library/.codymoon-gureum.XXXXXXXX") || return 1
    source="$stage/Gureum.app"
    dest="$user_dir/Gureum.app"
    if ! /usr/bin/ditto "$app" "$source" ||
       [[ -e "$dest" || -L "$dest" ]] ||
       ! /bin/mv -n "$source" "$user_dir/" || [[ -e "$source" ]]; then
      echo "구름 설치를 마치지 못했어요. 임시 폴더를 확인하세요. $stage" >&2
      return 1
    fi
    /bin/rmdir "$stage" || true
    echo "현재 계정에 구름을 복사했어요. 나중에 입력 소스에서 구름을 해제한 뒤 이 파일을 직접 삭제하세요."
    echo "$dest"
    app="$dest"
    new=0
  done
}

failed=0
reload=0
for mode in "$@"; do
  case "$mode" in
    status) "$tool" status; exit $? ;;
    restore)
      "$tool" restore-input || failed=1
      # Let Text Input Services finish updating preferred languages and shortcuts.
      sleep 2
      ;;
    gureum)
      prepare_gureum || exit 1
      "$tool" remember-gureum || exit 1
      "$tool" register "$GUREUM_APP" || exit 1
      sleep 1
      # A newly registered input method may require confirmation by the user.
      # Never repeatedly request activation or assume the child mode is usable.
      "$tool" gureum || echo "입력 소스 목록을 다시 확인해요."
      for tick in 1 2 3 4 5; do
        sleep 1
        if "$tool" check-input gureum 2>/dev/null; then
          "$tool" status
          exit $?
        fi
      done
      "$tool" status
      echo "구름 앱 설치 확인 완료 · 두벌식은 직접 추가해야 해요."
      echo "시스템 설정 → 키보드 → 텍스트 입력 → 편집 → ＋ → 한국어에서 파란 구름 아이콘의 두벌식을 선택하세요."
      echo "목록에 없으면 작업을 저장한 뒤 로그아웃하고 다시 로그인하세요. 관리 정책으로 차단된 경우에는 기본 두벌식을 사용하세요."
      /usr/bin/open 'x-apple.systempreferences:com.apple.Keyboard-Settings.extension' || echo "시스템 설정에서 키보드를 여세요."
      exit 3
      ;;
  esac
  if "$tool" "$mode"; then
    case "$mode" in
      korean)
        sleep 1
        if ! "$tool" check-input "$mode" 2>/dev/null; then
          "$tool" "$mode" || failed=1
          sleep 1
          "$tool" check-input "$mode" || failed=1
        fi ;;
      keys-default|keys-swap|restore|scroll) reload=1 ;;
    esac
  else
    failed=1
  fi
done
if [[ $reload == 1 ]]; then sleep 1; fi
echo "현재 계정에 저장된 값"
"$tool" status || failed=1
if [[ "$1" == restore ]]; then
  echo "구름 앱 자체는 지우지 않아요. 이번에 설치했다면 입력 소스에서 해제한 뒤 ~/Library/Input Methods/Gureum.app을 Finder에서 제거할 수 있어요."
fi
echo "바로 반영되지 않으면 작업을 저장한 뒤 로그아웃하고 다시 로그인하세요."
exit "$failed"
