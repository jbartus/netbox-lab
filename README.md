# what is this
a terraform project that builds short-lived netbox labs in aws.  it exists for three things:

- hands-on learning: finding out how a netbox feature works by building it
- proving and testing: each component is a reproducible example that shows something works, or shows where it breaks
- demonstrations: a live environment to show that feature to someone else

NOTE: this is a TEMPORARY LAB environment.  
it is all written/designed with the expectation that the environment be SHORT LIVED (hours, not days).  
nothing in here is to be taken as best practice or production level config.

# how to use it
1. `cp terraform.tfvars.example terraform.tfvars`
2. `ui/ui.sh` opens the lab's web page
3. sign in to aws, tick what you want, hit `init` then `apply`
4. do your hacking/testing/demo from the links and shell tabs it gives you
5. hit `destroy`

# everything else
ask your agent.  `AGENTS.md` has further details for setup and debugging.
