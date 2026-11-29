# rp_rnd: probe of the script command getRnd (tests/replay/rnd_probe.py). Not shipped with TWX.
# Five draws over 1..1000000 right after load, echoed on one line, then halt.
getRnd $a 1 1000000
getRnd $b 1 1000000
getRnd $c 1 1000000
getRnd $d 1 1000000
getRnd $e 1 1000000
echo "*RND " $a " " $b " " $c " " $d " " $e "*"
halt
