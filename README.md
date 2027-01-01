# what is this
a terraform project that builds short-lived netbox labs in aws.  it exists for three things:

- hands-on learning: finding out how a netbox feature works by building it
- proving and testing: each component is a reproducible example that shows something works, or shows where it breaks
- demonstrations: a live environment to show that feature to someone else

NOTE: this is a TEMPORARY LAB environment.  
it is all written/designed with the expectation that the environment be SHORT LIVED (hours, not days).  
nothing in here is to be taken as best practice or production level config.

# how to use it
1. clone this repo and `cd` into it
   ```
   git clone https://github.com/jbartus/netbox-lab.git
   cd netbox-lab
   ```
1. copy the example variables file to your own
   ```
   cp terraform.tfvars.example terraform.tfvars
   ```
1. start the ui, which opens the lab's web page
   ```
   ./ui/ui.sh
   ```
1. click `init`
1. sign in to aws
1. toggle on what you want
1. click `apply`
1. do your hacking/testing/demo from the links and shell tabs it gives you
1. click `destroy`

# everything else
ask your agent.  `AGENTS.md` has further details for setup and debugging.
