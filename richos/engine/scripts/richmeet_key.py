"""Open a one-use host ticket without putting it in the process arguments."""
import ctypes as c
import re
import sys

P = c.c_void_p
N = c.c_long
CF = c.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')


def bind(lib, name, result, *args):
    fn = getattr(lib, name)
    fn.argtypes = list(args)
    fn.restype = result
    return fn


def string(value):
    return bind(CF, 'CFStringCreateWithCString', P, P, c.c_char_p, c.c_uint32)(None, value, 0x08000100)


def main(action):
    body = sys.stdin.buffer.read(1024)
    if action == 'open' and re.fullmatch(rb'https://meet\.richos\.ceo/host#[\w-]{32}', body):
        url = bind(CF, 'CFURLCreateWithString', P, P, P, P)(None, string(body), None)
        services = c.CDLL('/System/Library/Frameworks/CoreServices.framework/CoreServices')
        if url and bind(services, 'LSOpenCFURLRef', c.c_int, P, P)(url, None) == 0:
            return
    raise ValueError('Invalid RichMeet action')


if __name__ == '__main__':
    try:
        main(*sys.argv[1:])
    except Exception:
        sys.exit('RichMeet could not complete the Mac request.')

