# Docker Usage

The dockerfile is intended to be a dev environment.
Build it and start it running in the background with:
```bash
docker compose up -d
```

Then you can attach to it in a bash shell with:
```bash
docker compose exec gem5-dev bash
```

To detach just exit bash.
In there you should build and run benchmarks and such.

Eventually if you want to stop it running in the background you can do:
```bash
docker compose down
```

# Getting benchmarks

`./configs/spec/spec2k6_spec2k17.py` has been heavily modified for local dev.
Its new behavior is that if you request a benchmark it tries to copy it from eceprog
into `./benches/[...]`, and it creates a gem5 Process that will execute in there.

This means that you need to be on the Purdue network and you will prolly have to manually
log in to eceprog, because the dockerfile doesn't copy your ssh keys.

I tried to make it prompt u nicely tho, and it only ever copies once per benchmark, so
I think it's reasonable.
