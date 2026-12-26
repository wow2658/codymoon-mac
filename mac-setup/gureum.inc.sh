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
