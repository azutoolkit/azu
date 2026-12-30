flint logs --follow          # every host in one stream, on through a deploy
flint exec -- sh             # a shell in the running container
flint monitor                # load, memory, requests, queries, jobs
flint rollback               # the release before, live again
flint accessory verify db    # restore the latest backup, to see that it works
flint preview up 12          # a pull request at an address of its own
