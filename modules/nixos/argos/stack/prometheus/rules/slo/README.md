# SLO rules

Recording and alert rules for the suite's service level objectives go here,
one file per objective, named `<goal>.yml`. Prometheus loads every `*.yml`
in this directory (`rule_files` in `../../prometheus.yml`), so an empty
directory is valid.

The suite generates them from its Goal nodes: each Goal gives the dimension,
the indicator (a ratio of good to total events, as PromQL), the target and
the window. Generated files are committed here like any other configuration,
and reach argos with `argos-deploy`.
