#!/usr/bin/env sh
set -eu
# Files git writes during the pull must stay world-readable: mysqld (uid 1001)
# reads config/mysql/my.cnf, which nothing here chmods after the pull.
umask 022

repo=/web
cron_dir=$repo/config/cron
logrotate_dir=$repo/config/logrotate
mysql_dir=$repo/config/mysql
php_cron_file=$cron_dir/php-cron.cron
# Where the crontab file php-cron has mounted waits while git writes the new version.
# In .git: same filesystem, and never part of the worktree.
php_cron_hold=$repo/.git/php-cron.cron.mounted
container_cron=/etc/cron.d/tasks
container_mysql_cnf=/etc/my.cnf.d/my.cnf
permission_guard_active=0

nginx_bind_files='config/nginx/nginx.conf
config/nginx/bitrix.conf
config/nginx/fastcgi.conf
config/nginx/bots.conf
config/nginx/security_headers.conf
config/nginx/static-cdn.conf'

fail() {
  echo "pull-public: $*" >&2
  exit 1
}

inode_or_missing() {
  if [ -e "$1" ]; then
    stat -c %i "$1"
  else
    echo missing
  fi
}

container_is_running() {
  [ "$(docker inspect --format '{{.State.Running}}' "$1" 2>/dev/null || echo false)" = true ]
}

nginx_bind_signature() {
  for relative_path in $nginx_bind_files; do
    printf '%s:%s\n' "$relative_path" "$(inode_or_missing "$repo/$relative_path")"
  done
}

nginx_container_bind_signature() {
  for relative_path in $nginx_bind_files; do
    container_path=/etc/nginx/${relative_path##*/}
    container_inode=$(docker exec nginx stat -c %i "$container_path" 2>/dev/null || echo missing)
    printf '%s:%s\n' "$relative_path" "$container_inode"
  done
}

# stale_php_binds <container>: prints the config/php files the container still reads in
# their previous version, including those the pull removed. The paths come from the
# container, so they follow its PHP version. Fails when the container cannot be read.
stale_php_binds() {
  docker exec "$1" true 2>/dev/null </dev/null || return 1
  docker inspect --format '{{range .Mounts}}{{.Source}} {{.Destination}}{{"\n"}}{{end}}' "$1" |
    while read -r host_path container_path; do
      case "$host_path" in "$repo"/config/php/*) ;; *) continue ;; esac
      container_inode=$(docker exec "$1" stat -L -c %i "$container_path" 2>/dev/null </dev/null || echo unreadable)
      [ "$container_inode" = "$(stat -L -c %i "$host_path" 2>/dev/null || echo missing)" ] ||
        printf ' %s' "${host_path#"$repo"/}"
    done
}

# git writes a changed file anew, while the bind mount stays on the old inode. So the
# mounted crontab is set aside before the merge, gets the new text, and takes its name
# back: cron in the container reads it within a minute, and nothing it runs is cut off by
# a restart. It is renamed and never hard-linked, because cron skips a file that has a
# second link. Does nothing when no crontab is set aside, so it is safe on every exit.
return_php_cron_file() {
  [ -e "$php_cron_hold" ] || return 0
  if [ -e "$php_cron_file" ]; then
    echo "pull-public: updating the crontab php-cron has mounted"
    sudo -n cp "$php_cron_file" "$php_cron_hold" || return 1
  fi
  sudo -n mv -f "$php_cron_hold" "$php_cron_file"
}

# restore_protected_dir <dir>: the directory and its regular files go back to
# root, the directory to mode 0755 and the files to 0644, the state fix-rights.sh
# sets. cron and logrotate skip files that are not root-owned or are
# group-writable.
restore_protected_dir() {
  sudo -n chown root:root "$1" || restore_status=1
  sudo -n chmod 0755 "$1" || restore_status=1
  for protected_file in "$1"/*; do
    [ -f "$protected_file" ] || continue
    sudo -n chown root:root "$protected_file" || restore_status=1
    sudo -n chmod 0644 "$protected_file" || restore_status=1
  done
}

restore_protected_permissions() {
  restore_status=0

  echo "pull-public: restoring protected ownership and file modes"
  restore_protected_dir "$cron_dir"
  restore_protected_dir "$logrotate_dir"

  if [ "$restore_status" -ne 0 ]; then
    echo "pull-public: failed to restore protected ownership or modes" >&2
    return 1
  fi
}

restore_on_exit() {
  exit_status=$?
  trap - EXIT
  trap '' HUP INT TERM
  if [ "$permission_guard_active" -eq 1 ]; then
    if ! return_php_cron_file; then
      echo "pull-public: failed to put $php_cron_file back from $php_cron_hold" >&2
      exit_status=1
    fi
    if ! restore_protected_permissions; then
      exit_status=1
    fi
  fi
  exit "$exit_status"
}

on_signal() {
  exit "$1"
}

test_fresh_nginx_configuration() {
  nginx_image=$(docker inspect --format '{{.Config.Image}}' nginx) ||
    fail "cannot determine the running nginx image"
  # The test container must resolve the php upstream, so it joins php's
  # network (the compose default). nginx itself also sits on the adminer
  # network, which sorts first in its network list and has no php in it.
  nginx_network=$(
    docker inspect \
      --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{"\n"}}{{end}}' \
      php | sed -n '1p'
  ) || fail "cannot determine the php network"
  [ -n "$nginx_network" ] || fail "php has no Docker network"

  for required_path in \
    "$repo/private/nginx" \
    "$repo/private/nginx/empty.conf" \
    "$repo/private/letsencrypt" \
    "$repo/web/prod" \
    "$repo/web/dev" \
    "$repo/config/nginx/nginx.conf" \
    "$repo/config/nginx/bitrix.conf" \
    "$repo/config/nginx/fastcgi.conf" \
    "$repo/config/nginx/bots.conf" \
    "$repo/config/nginx/security_headers.conf" \
    "$repo/config/nginx/static-cdn.conf" \
    "$repo/config/nginx/conf.d"; do
    [ -e "$required_path" ] || fail "$required_path is unavailable for nginx validation"
  done

  docker run --rm --entrypoint nginx \
    --network "$nginx_network" \
    -v "$repo/web/prod:/web/prod:ro" \
    -v "$repo/web/dev:/web/dev:ro" \
    -v "$repo/config/nginx/nginx.conf:/etc/nginx/nginx.conf:ro" \
    -v "$repo/config/nginx/bitrix.conf:/etc/nginx/bitrix.conf:ro" \
    -v "$repo/config/nginx/fastcgi.conf:/etc/nginx/fastcgi.conf:ro" \
    -v "$repo/config/nginx/bots.conf:/etc/nginx/bots.conf:ro" \
    -v "$repo/config/nginx/security_headers.conf:/etc/nginx/security_headers.conf:ro" \
    -v "$repo/config/nginx/static-cdn.conf:/etc/nginx/static-cdn.conf:ro" \
    -v "$repo/config/nginx/conf.d:/etc/nginx/conf.d:ro" \
    -v "$repo/private/nginx/empty.conf:/etc/nginx/conf.d/localhost.conf:ro" \
    -v "$repo/private/nginx:/etc/nginx/private.conf.d:ro" \
    -v "$repo/private/letsencrypt:/etc/nginx/letsencrypt:ro" \
    "$nginx_image" -t
}

# shellcheck source=scripts/deploy-user.sh
. "$repo/scripts/deploy-user.sh"
[ "$(id -un)" = "$deploy_user" ] || fail "must run as $deploy_user"
[ -d "$repo" ] || fail "$repo does not exist"
[ "$(git -C "$repo" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] ||
  fail "$repo is not a git worktree"
[ "$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" = "$repo" ] ||
  fail "$repo is not the worktree root"
[ "$(git -C "$repo" branch --show-current 2>/dev/null)" = master ] ||
  fail "$repo is not on master"
[ "$(git -C "$repo" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)" = origin/master ] ||
  fail "$repo does not track origin/master"

origin=$(git -C "$repo" remote get-url origin 2>/dev/null) ||
  fail "$repo has no origin remote"
case "$origin" in
git@github.com:paskal/bitrix.infra.git | \
  ssh://git@github.com/paskal/bitrix.infra.git | \
  https://github.com/paskal/bitrix.infra.git) ;;
*)
  fail "$repo has an unexpected origin remote"
  ;;
esac

# fix-rights.sh, run by cron as root, takes the protected directories back to
# root. Doing that mid-pull makes git fail to replace a file, so both scripts
# hold a lock on the repository directory while they change these owners. It is
# released once the owners are restored; git gets the descriptor closed, so a
# background gc it starts does not keep holding it.
command -v flock >/dev/null 2>&1 || fail "flock is not installed"
exec 9<"$repo"
flock -w 600 9 || fail "fix-rights.sh still holds the repository lock after 10 minutes"

# A run that was killed leaves the crontab set aside, which reads as a changed worktree.
return_php_cron_file || fail "cannot put $php_cron_file back from $php_cron_hold"
git -C "$repo" diff --quiet || fail "$repo has unstaged tracked changes"
git -C "$repo" diff --cached --quiet || fail "$repo has staged changes"
[ -z "$(git -C "$repo" ls-files --others --exclude-standard -- config/cron config/logrotate)" ] ||
  fail "protected config directories contain untracked files"
[ -d "$cron_dir" ] || fail "$cron_dir does not exist"
[ -d "$logrotate_dir" ] || fail "$logrotate_dir does not exist"

old_head=$(git -C "$repo" rev-parse HEAD) || fail "cannot read the current commit"

trap restore_on_exit EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
permission_guard_active=1

echo "pull-public: granting $deploy_user temporary write access to protected config directories"
sudo -n chown "$deploy_user:$(id -gn)" "$cron_dir" "$logrotate_dir"

echo "pull-public: pulling public infrastructure"
git -C "$repo" fetch origin master 9<&-
# A crontab the incoming commit adds has nothing to set aside, and one it removes must not
# come back: the check after the merge reports it missing.
if [ -e "$php_cron_file" ] &&
  git -C "$repo" cat-file -e "FETCH_HEAD:${php_cron_file#"$repo"/}" 2>/dev/null &&
  ! git -C "$repo" diff --quiet HEAD FETCH_HEAD -- "$php_cron_file"; then
  sudo -n mv "$php_cron_file" "$php_cron_hold"
fi
git -C "$repo" merge --ff-only FETCH_HEAD 9<&-
# The crontab is root-owned, and cron skips it otherwise, so owner and mode are restored
# only after it has its name back.
return_php_cron_file

restore_protected_permissions
permission_guard_active=0
trap - EXIT HUP INT TERM
exec 9<&-

new_head=$(git -C "$repo" rev-parse HEAD) || fail "cannot read the updated commit"

[ -e "$php_cron_file" ] || fail "$php_cron_file is missing after pull"
# Collects what the operator has to do; it is reported at the end, after the nginx step.
stale=
host_cron_inode=$(inode_or_missing "$php_cron_file")
if container_is_running php-cron; then
  if ! container_cron_inode=$(docker exec php-cron stat -c %i "$container_cron"); then
    stale="cannot read the crontab inside php-cron; check its state. "
  elif [ "$host_cron_inode" != "$container_cron_inode" ]; then
    echo "pull-public: php-cron bind inode is stale; restarting php-cron"
    docker restart php-cron
    host_inode=$(inode_or_missing "$php_cron_file")
    container_inode=$(docker exec php-cron stat -c %i "$container_cron") ||
      fail "cannot verify the php-cron bind inode"
    [ "$host_inode" = "$container_inode" ] ||
      fail "php-cron bind inode mismatch (host $host_inode, container $container_inode)"
    echo "pull-public: php-cron bind inode verified: $host_inode"
  else
    echo "pull-public: php-cron restart not required"
  fi
else
  echo "pull-public: php-cron is stopped; leaving it stopped"
fi

host_nginx_bind_signature=$(nginx_bind_signature)
nginx_running=0
container_nginx_bind_signature=$host_nginx_bind_signature
if container_is_running nginx; then
  nginx_running=1
  container_nginx_bind_signature=$(nginx_container_bind_signature)
fi

nginx_runtime_changed=0
for nginx_path in $nginx_bind_files config/nginx/conf.d; do
  if ! git -C "$repo" diff --quiet "$old_head" "$new_head" -- "$nginx_path"; then
    nginx_runtime_changed=1
    break
  fi
done

if [ "$host_nginx_bind_signature" != "$container_nginx_bind_signature" ]; then
  nginx_runtime_changed=1
fi

if [ "$nginx_runtime_changed" -eq 1 ]; then
  [ "$nginx_running" -eq 1 ] || fail "nginx is stopped; configuration was not activated"
  if [ "$host_nginx_bind_signature" != "$container_nginx_bind_signature" ]; then
    echo "pull-public: nginx file-bind inode is stale; testing fresh mounts"
    test_fresh_nginx_configuration
    echo "pull-public: restarting nginx to rebind public configuration"
    docker restart nginx
    rebound_nginx_bind_signature=$(nginx_container_bind_signature)
    [ "$host_nginx_bind_signature" = "$rebound_nginx_bind_signature" ] ||
      fail "nginx file-bind inode mismatch after restart"
    docker exec nginx nginx -t
  else
    echo "pull-public: testing directory-mounted nginx configuration"
    docker exec nginx nginx -t
    echo "pull-public: reloading nginx"
    docker exec nginx nginx -s reload
  fi
else
  echo "pull-public: nginx runtime configuration unchanged"
fi

# my.cnf and the PHP settings are file-level binds too, read only at the start of their
# containers. A restart interrupts the site or a running job, so it is left to the
# operator; the check repeats on every pull until the containers read the current files.
if container_is_running mysql; then
  host_mysql_inode=$(inode_or_missing "$mysql_dir/my.cnf")
  if ! container_mysql_inode=$(docker exec mysql stat -c %i "$container_mysql_cnf" 2>/dev/null); then
    stale="${stale}cannot read my.cnf inside the mysql container; check its state (restarting or crash-looping?) before restarting it. "
  elif [ "$host_mysql_inode" != "$container_mysql_inode" ]; then
    stale="${stale}mysql still reads the previous my.cnf (host inode $host_mysql_inode, container $container_mysql_inode); restart it when convenient: docker restart --timeout 120 mysql. "
  else
    echo "pull-public: mysql reads the current my.cnf"
  fi
else
  echo "pull-public: mysql is stopped; it reads my.cnf when it starts"
fi
for php_container in php php-cron; do
  container_is_running "$php_container" || continue
  if ! stale_files=$(stale_php_binds "$php_container"); then
    stale="$stale$php_container cannot be read, so its PHP settings are not checked. "
  elif [ -n "$stale_files" ]; then
    # Recreated and not restarted: a restart keeps the old list of mounts, so the container
    # would not start without a removed file and would miss a file the commit added.
    recreate="cd $repo && COMPOSE_PROFILES=certs,monitoring,hooks docker compose up -d --force-recreate --no-deps $php_container"
    # nginx keeps the old address of php until a reload, which an invalid configuration refuses
    [ "$php_container" != php ] || recreate="docker exec nginx nginx -t && $recreate && docker exec nginx nginx -s reload"
    stale="$stale$php_container still reads the previous$stale_files; recreate it when convenient, php-cron while it runs no job: $recreate. "
  else
    echo "pull-public: $php_container reads the current PHP settings"
  fi
done
[ -z "$stale" ] || fail "pulled $new_head, but $stale"

echo "pull-public: deployment complete at $new_head"
