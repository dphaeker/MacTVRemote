"""Stand-in for the netifaces package.

pyremoteplay imports netifaces at load time but only calls it for directed
broadcasts, which it uses on Windows. Returning no interfaces makes it fall
back to a normal broadcast.
"""

AF_INET = 2


def interfaces():
    return []


def ifaddresses(_interface):
    return {}
