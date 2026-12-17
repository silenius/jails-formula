{% from "jails/map.jinja" import jails with context %}

include:
  - jails.jail_conf
  - jails.freebsd_update
  {%- if jails.use_zfs %}
  - zfs.fs
  {%- endif %}

# Root directory for all jails

jail_root:
  file.directory:
    - name: {{ jails.root }}
    - user: root
    - group: wheel
    - require_in:
      - file: jail_etc_jail_conf
    {% if jails.use_zfs %}
    - require:
      - sls: zfs.fs
    {% endif %}

jail_enable:
  sysrc.managed:
    - name: jail_enable
    - value: "YES"

{% if jails.rc_conf_jail_list %}

jail_list:
  sysrc.managed:
    - name: jail_list
    - value: "{{ jails.sysrc_jail_list }}"

{% endif %}

{% for jail, cfg in jails.instances.items() %}

{% if cfg.present %}

###################
# JAIL IS PRESENT #
###################

#######################
# JAIL ROOT DIRECTORY #
#######################

{{ jail }}_directory:
  file.managed:
    - name: {{ cfg.root | path_join('.saltstack') }}
    - contents_pillar: jails:instances:{{ jail }}:version
    - mode: 600
    - user: root
    - group: wheel
    {%- if not jails.use_zfs %}
    - makedirs: True
    {%- endif %}
    - unless: 
      - test -f {{ cfg.root | path_join('.saltstack') }}

########
# SETS #
########

{{ jail }}_sets_dir:
  file.directory:
    - name: {{ jails.cache_dir | path_join(cfg.version, 'sets') }}
    - user: root
    - group: wheel
    - mode: 755
    - makedirs: True

{% for set in cfg.sets %}

{{ jail }}_fetch_set_{{ set }}:
  cmd.run:
    - name: fetch {{ cfg.get('fetch_url', 'https://download.freebsd.org/ftp/releases/' ~ cfg.arch).rstrip('/') ~ '/' ~ cfg.version ~ '/' ~ set }} -4 -q -o {{ jails.cache_dir | path_join(cfg.version, 'sets', set) }}
    - cwd: /tmp
    - require:
      - file: {{ jail }}_sets_dir
    - unless:
      - fun: file.file_exists
        args:
          - {{ jails.cache_dir | path_join(cfg.version, 'sets', set) }}

{{ jail }}_set_{{ set }}:
  cmd.run:
    - name: tar -xf {{ jails.cache_dir | path_join(cfg.version, 'sets', set) }} -C {{ cfg.root }} 
    - cwd: /tmp
    - onchanges:
      - file: {{ jail }}_directory
    {% if cfg.run_freebsd_update %}
    - onchanges_in:
      - cmd: {{ jail }}_freebsd_update_fetch_install
    {% endif %}
    - require:
      - cmd: {{ jail }}_fetch_set_{{ set }}
    - require_in:
      - file: {{ jail }}_rc_conf
      - file: jail_etc_jail_conf

{% endfor %}  # SETS

#####################
# JAIL /etc/rc.conf #
#####################

# Workaround PR 240875

{{ jail }}_rc_conf:
  file.managed:
    - name: {{ cfg.root | path_join('etc', 'rc.conf') }}
    - user: root
    - group: wheel
    - mode: 644
    - require:
      - file: {{ jail }}_directory

{{ jail }}_dev:
  file.directory:
    - name: {{ cfg.root | path_join('dev') }}
    - user: root
    - group: wheel
    - mode: 555
    - require_in:
      - cmd: {{ jail }}_start
    - require:
      - file: {{ jail }}_directory

{% for rc_param, rc_value in cfg.rc_conf.items() %}

{{ jail }}_rc_conf_{{ rc_param }}:
  cmd.run:
    - name: sysrc -f {{ cfg.root | path_join('etc', 'rc.conf') }} {{ rc_param }}="{{ rc_value }}"
    - require_in:
      - cmd: {{ jail }}_start
    - require:
      - file: {{ jail }}_rc_conf
    #- onchanges:
    #  - file: {{ jail }}_directory
    - prereq_in:
      - cmd: {{ jail }}_once_stop
    - unless:
      - sysrc -f {{ cfg.root | path_join('etc', 'rc.conf') }} -v -c {{ rc_param }}="{{ rc_value }}"

  {#
  sysrc.managed:
    - name: {{ rc_param }}
    - value: {{ rc_value }}
    - file: {{ cfg.root | path_join('etc', 'rc.conf') }}
    - require_in:
      - cmd: {{ jail }}_start
    - require:
      - file: {{ jail }}_rc_conf
    #- onchanges:
    #  - file: {{ jail }}_directory
    - prereq_in:
      - cmd: {{ jail }}_once_stop
  #}
{% endfor %}  # RC_CONF

#########################
# JAIL /etc/resolv.conf #
#########################

{% if cfg.resolv_conf is defined %} 

{{ jail }}_resolv_conf:
  file.managed:
    - name: {{ cfg.root | path_join('etc', 'resolv.conf') }}
    - user: root
    - group: wheel
    - mode: 644
    - contents: |
        {{ cfg.resolv_conf|indent(8) }}
    - require_in:
      - cmd: {{ jail }}_start
    - require:
      - file: {{ jail }}_directory

{% endif %}

###########
# PATCHES #
###########

{% for patch in cfg.get('patches', ()) %}

{{ jail }}_patch_{{ patch.target }}_{{ loop.index }}:
  file.patch:
    - name: {{ cfg.root | path_join(patch.target) }} 
    - source: salt://jails/files/patches/{{ cfg.version | path_join(patch.diff) }}
    - onchanges:
      - file: {{ jail }}_directory

# /etc/login.conf

{% if patch.target == '/etc/login.conf' %}

{{ jail }}_cap_mkdb_{{ loop.index }}:
  cmd.run:
    - name: /usr/sbin/jexec {{ jail }} cap_mkdb /etc/login.conf 
    - cwd: {{ cfg.root }} 
    - onchanges:
      - file: {{ jail }}_patch_{{ patch.target }}_{{ loop.index }}
    - require:
      - cmd: {{ jail }}_start

# /etc/aliases

{% elif patch.target == '/etc/aliases' %}

{{ jail }}_newaliases_{{ loop.index }}:
  cmd.run:
    - name: /usr/sbin/jexec {{ jail }} newaliases 
    - cwd: {{ cfg.root }} 
    - onchanges:
      - file: {{ jail }}_patch_{{ patch.target }}_{{ loop.index }}
    - require:
      - cmd: {{ jail }}_start

{% endif %}

{% endfor %}

#################################
# JAIL /etc/freebsd-update.conf #
#################################

{% if cfg.run_freebsd_update %}
{{ jail }}_freebsd_update_conf:
  file.replace:
    - name: {{ cfg.root | path_join('etc', 'freebsd-update.conf') }}
    - pattern: |
        ^Components\s+.*
    - repl: |
        Components world
    - backup: False
    - onchanges:
      - cmd: {{ jail }}_set_base.txz
    - require_in:
      - cmd: {{ jail }}_freebsd_update_fetch_install
{% endif %}

####################
# PKG REPOSITORIES #
####################

{{ jail }}_pkg_repos:
  file.directory:
    - name: {{ cfg.root | path_join('usr', 'local', 'etc', 'pkg', 'repos') }}
    - user: root
    - group: wheel
    - makedirs: True
    - mode: 755
    - require:
      - file: {{ jail }}_directory

{% for rname, rconfig in cfg.get('pkg', {}).items() %}

{{ jail }}_pkg_repo_{{ rname }}:
  file.managed:
    - name: {{ cfg.root | path_join('usr', 'local', 'etc', 'pkg', 'repos', rname ~ '.conf') }}
    - user: root
    - group: wheel
    - mode: 644
    - contents: |
        {{ rname }}: {
          {%- for rkey, rvalue in rconfig.items() %}
            {%- if rkey in ('url', 'mirror_type', 'signature_type', 'pubkey', 'fingerprints') %}
              {{ rkey }}: "{{ rvalue.strip('"') }}",
            {%- elif rkey in ('ip_version', 'priority') %}
              {{ rkey }}: {{ rvalue }},
            {%- elif rkey in ('enabled', ) %}
              {{ rkey }}: {{ 'yes' if rvalue else 'no' }},
            {%- endif %}
          {%- endfor %}
        }
    - require:
      - file: {{ jail }}_pkg_repos

{% endfor %}

##############
# JAIL FSTAB #
##############

{% for fstab in cfg.get('fstab', ()) %}

{% if fstab.get('present', True) %}

{%- if fstab.fstype == 'nullfs' %}

# We mount_nullfs a directory from the HOST, ensure that the directory exists.
# If you need a separate ZFS dataset, ensure that it is created before.

{{ jail }}_{{ fstab.device }}_fstab_device:
  file.directory:
    - name: {{ fstab.device }}
    - user: {{ fstab.get('user', 'root') }}
    - group: {{ fstab.get('group', 'wheel') }}
    - mode: {{ fstab.get('mode', 755) }}
    - makedirs: True
    - require_in:
      - file: {{ jail }}_fstab
    - require:
      - file: {{ jail }}_directory
    {% if jails.use_zfs %}
      - sls: zfs.fs
    {% endif %}

{%- endif %}

# The mountpoint directory in the jail.

{{ jail }}_{{ fstab.device }}_fstab_mount_point:
  file.directory:
    - name: {{ fstab.mount_point }}
    {% if not salt.mount.is_mounted(fstab.mount_point) %}
    - user: {{ fstab.get('user', 'root') }}
    - group: {{ fstab.get('group', 'wheel') }}
    - mode: {{ fstab.get('mode', 755) }}
    {% endif %}
    {%- if fstab.fstype in ('nfs', 'nullfs') %}
    - makedirs: True
    {%- endif %}
    - require:
      - file: {{ jail }}_directory
    - require_in:
      - file: {{ jail }}_fstab

{% endif %}  # fstab.present

{% endfor %}

{{ jail }}_fstab:
  file.managed:
    - name: /etc/fstab.{{ jail }}
    - user: root
    - group: wheel
    - mode: 644
    - contents: |
        # File managed by Saltstack, do not modify!
        {% for fstab in cfg.get('fstab', ()) if fstab.get('present', True) %}
        {{ fstab.device }} {{ fstab.mount_point }} {{ fstab.fstype }} {{ fstab.opts }} 0 0
        {%- endfor %}
    - require_in:
      - cmd: {{ jail }}_start

{% if cfg.get('write_jail_conf_d_file', False) %}
{{ jail }}_jail_conf_d:
  file.managed:
    - name: {{ jails.jail_conf_d | path_join(jail) ~ '.conf' }}
    - user: root
    - group: wheel
    - mode: 644
    - makedirs: True
    - contents: |
        # File managed by Saltstack, do not modify!
        {{ jail }} {
        {{ cfg.jail_conf|indent(10) }}
        }
    - prereq_in:
      - cmd: {{ jail }}_once_stop
    - require_in:
      - cmd: {{ jail }}_start
{% endif %}

{{ jail }}_once_stop:
  cmd.run:
    - name: service jail onestop {{ jail }}
    - cwd: /tmp
    - prereq:
      - file: {{ jail }}_fstab
    - onlyif:
      - fun: jail.status
        args:
          - {{ jail }}

##############
# START JAIL #
##############

{{ jail }}_start:
  cmd.run:
    - name: service jail onestart {{ jail }}
    - cwd: /tmp
    - shell: /bin/sh
    - require:
      - file: jail_etc_jail_conf
      {% if jails.rc_conf_jail_list %}
      - sysrc: jail_list
      {% endif %}
    {% if cfg.run_freebsd_update %}
    - require_in:
      - cmd: {{ jail }}_freebsd_update_fetch_install
    {% endif %}
    - onlyif: 
      - (! jls name | grep -q {{ jail }} && ( test -z $(sysrc -n jail_list) || sysrc -n jail_list|grep -qE "(^|[[:space:]]){{ jail }}($|[[:space:]])")) > /dev/null 2>&1 
#    - onchanges:
#      - file: {{ jail }}_directory
#      - cmd: {{ jail }}_once_stop

#####################
# JAIL INIT SCRIPTS #
#####################

{% for init_script in cfg.get('init_scripts', ()) %}

{{ jail }}_{{ init_script }}:
  cmd.script:
    - name: {{ init_script }}
    - env:
      - ASSUME_ALWAYS_YES: "YES"
      - JAILS_ROOT: {{ jails.root }}
      - JAIL_ROOT: {{ cfg.root }}
      - JAIL_RELEASE: {{ cfg.version }}
      - JAIL_NAME: {{ jail }}
      - SALT_MASTER: {{ cfg.salt.master }}
      - MINION_ID: {{ cfg.salt.minion_id }}
      - PKG_SALT: {{ cfg.salt.pkg|default('') }}
    - require:
      - cmd: {{ jail }}_start
    {% if not cfg.get('force_init_scripts', False) %}
    - onchanges:
      - file: {{ jail }}_directory
    {% endif %}

{% endfor %}  # INIT SCRIPTS

{% else %}

##################
# JAIL IS ABSENT #
##################

#############
# STOP JAIL #
#############

{{ jail }}_stop:
  cmd.run:
    - name: service jail onestop {{ jail }}
    - cwd: /tmp
    - require_in:
      - file: jail_etc_jail_conf
      {% if jails.rc_conf_jail_list %}
      - sysrc: jail_list
      {% endif %}
    - onlyif:
      - fun: jail.status
        args:
          - {{ jail }}

{{ jail }}_fstab:
  file.absent:
    - name: /etc/fstab.{{ jail }}
    - require:
      - cmd: {{ jail }}_stop

{{ jail }}_conf_d:
  file.absent:
    - name: {{ jails.jail_conf_d | path_join(jail) ~ '.conf' }}
    - require:
      - cmd: {{ jail }}_stop

{% if cfg.purge_if_absent|default(False) %}

{% if jails.use_zfs %}

{% else %}

{{ jail }}_chflags_noschg:
  cmd.run:
    - name: /bin/chflags -R noschg {{ cfg.root }}
    - cwd: /tmp
    - require:
      - cmd: {{ jail }}_stop

{{ jail }}_remove_directory:
  file.absent:
    - name: {{ cfg.root }}
    - require:
      - cmd: {{ jail }}_chflags_noschg

{% endif %}  # jails.use_zfs

{% endif %}  # jail.purge_if_absent

{% endif %}  # IF PRESENT
 
{% endfor %}  # JAILS LIST
