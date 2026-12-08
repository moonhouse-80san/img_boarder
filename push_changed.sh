#!/usr/bin/env bash
set -u

base_dir="${1:-$(cd "$(dirname "$0")" && pwd)}"
orig_dir="$(pwd)"

ok_repos=()
skip_repos=()
err_repos=()

prompt_read() {
  local prompt_text="$1"
  local var_name="$2"
  local input_val=""

  if [ -r /dev/tty ]; then
    read -r -p "$prompt_text" input_val < /dev/tty || true
  else
    read -r -p "$prompt_text" input_val || true
  fi

  printf -v "$var_name" '%s' "$input_val"
}

wait_any_key() {
  local prompt="${1:-아무 키나 누르면 종료합니다...}"
  echo ""
  echo "$prompt"
  if [ -r /dev/tty ]; then
    read -r -n 1 -s _ < /dev/tty || true
  else
    read -r -n 1 -s _ || true
  fi
  echo ""
}

pause_on_error() {
  local repo_root="$1"
  local reason="$2"
  local detail="${3:-}"

  err_repos+=("$repo_root — $reason")

  echo ""
  echo "------------------------------------------"
  echo "[ERROR] $repo_root"
  echo "원인: $reason"
  if [ -n "$detail" ]; then
    echo ""
    echo "$detail"
  fi
  echo "------------------------------------------"
  wait_any_key "아무 키나 누르면 다음 저장소로 계속 진행합니다..."
}

print_changed_files() {
  local status_output="$1"
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    local code path
    code="${line:0:2}"
    path="${line:3}"
    echo "  - [$code] $path"
  done <<< "$status_output"
}

sync_repo() {
  local repo_root="$1"
  cd "$repo_root" || {
    pause_on_error "$repo_root" "폴더 이동 실패"
    return 1
  }

  local status_porcelain
  status_porcelain=$(git status --porcelain 2>&1) || {
    pause_on_error "$repo_root" "git status 확인 실패" "$status_porcelain"
    return 1
  }

  if [ -z "$status_porcelain" ]; then
    echo "[SKIP] $repo_root (변경된 파일 없음)"
    skip_repos+=("$repo_root (변경 없음)")
    return 0
  fi

  local branch
  branch=$(git rev-parse --abbrev-ref HEAD 2>&1) || {
    pause_on_error "$repo_root" "현재 브랜치 확인 실패" "$branch"
    return 1
  }

  echo "=========================================="
  echo "[SYNC] $repo_root ($branch)"
  echo "변경된 파일 목록:"
  print_changed_files "$status_porcelain"

  echo ""
  local proceed_choice=""
  prompt_read "이 저장소를 커밋·푸시할까요? (Y/n): " proceed_choice
  proceed_choice="${proceed_choice:-Y}"

  case "$proceed_choice" in
    n|N|no|NO|No)
      echo "[SKIP] $repo_root (사용자 선택으로 건너뜀)"
      skip_repos+=("$repo_root (사용자 건너뜀)")
      return 0
      ;;
    y|Y|yes|YES|Yes)
      ;;
    *)
      echo "[SKIP] $repo_root ('$proceed_choice' 입력 — 건너뜀)"
      skip_repos+=("$repo_root (입력 건너뜀: $proceed_choice)")
      return 0
      ;;
  esac

  local out
  if ! out=$(git add . 2>&1); then
    pause_on_error "$repo_root" "git add 실패" "$out"
    return 1
  fi

  local staged_list
  staged_list=$(git diff --cached --name-status 2>/dev/null || true)

  local commit_body=""
  local file_count=0
  local single_file_name=""

  if [ -n "$staged_list" ]; then
    echo "커밋 대상 파일:"
    while IFS=$'\t' read -r st f1 f2; do
      [ -z "$st" ] && continue
      file_count=$((file_count + 1))
      if [ -n "${f2:-}" ]; then
        echo "  - [$st] $f1 -> $f2"
        commit_body+="- [$st] $f1 -> $f2"$'\n'
        single_file_name="$(basename "$f2")"
      else
        echo "  - [$st] $f1"
        commit_body+="- [$st] $f1"$'\n'
        single_file_name="$(basename "$f1")"
      fi
    done <<< "$staged_list"
  fi

  local default_subject
  if [ "$file_count" -eq 1 ] && [ -n "$single_file_name" ]; then
    default_subject="${single_file_name} update"
  elif [ "$file_count" -gt 1 ]; then
    default_subject="Auto update ($branch): $(date '+%Y-%m-%d %H:%M:%S') (${file_count} files)"
  else
    default_subject="Auto update ($branch): $(date '+%Y-%m-%d %H:%M:%S')"
  fi

  echo ""
  echo "기본 커밋 제목: $default_subject"
  local custom_msg=""
  prompt_read "직접 입력할 커밋 메시지 (그냥 Enter 시 기본값 사용): " custom_msg

  local subject
  if [ -n "$custom_msg" ]; then
    subject="$custom_msg"
  else
    subject="$default_subject"
  fi

  if [ "$file_count" -eq 1 ] && [ -z "$custom_msg" ]; then
    if ! out=$(git commit -m "$subject" 2>&1); then
      pause_on_error "$repo_root" "git commit 실패" "$out"
      return 1
    fi
  else
    local body
    if [ -n "$commit_body" ]; then
      body=$'Changed files:\n'"${commit_body%$'\n'}"
    else
      body="Changed files: (none)"
    fi

    if ! out=$(git commit -m "$subject" -m "$body" 2>&1); then
      pause_on_error "$repo_root" "git commit 실패" "$out"
      return 1
    fi
  fi

  if ! out=$(git pull --rebase origin "$branch" 2>&1); then
    pause_on_error "$repo_root" "git pull --rebase 실패" "$out"
    return 1
  fi

  if ! out=$(git push origin "$branch" 2>&1); then
    pause_on_error "$repo_root" "git push 실패" "$out"
    return 1
  fi

  ok_repos+=("$repo_root ($branch, ${file_count} files)")
  echo "[DONE] $repo_root"
  return 0
}

found=0
while IFS= read -r -d '' git_dir; do
  found=1
  repo_root="$(dirname "$git_dir")"
  sync_repo "$repo_root" || true
  cd "$orig_dir" || exit 1
done < <(find "$base_dir" -maxdepth 3 -name ".git" -print0)

if [ "$found" -eq 0 ]; then
  echo "대상 Git 저장소를 찾지 못했습니다: $base_dir"
fi

echo ""
echo "=========================================="
echo "작업 요약"
echo "=========================================="

echo "성공 (${#ok_repos[@]}개):"
if [ "${#ok_repos[@]}" -eq 0 ]; then
  echo "  - 없음"
else
  for item in "${ok_repos[@]}"; do
    echo "  - $item"
  done
fi

echo ""
echo "건너뜀 (${#skip_repos[@]}개):"
if [ "${#skip_repos[@]}" -eq 0 ]; then
  echo "  - 없음"
else
  for item in "${skip_repos[@]}"; do
    echo "  - $item"
  done
fi

if [ "${#err_repos[@]}" -gt 0 ]; then
  echo ""
  echo "오류 (${#err_repos[@]}개):"
  for item in "${err_repos[@]}"; do
    echo "  - $item"
  done
fi
echo "=========================================="

wait_any_key "아무 키나 누르면 종료합니다..."