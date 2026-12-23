"""Mac Keychain operations for RichMeet. Input goes through stdin only."""
import base64
import ctypes as c
import re
import sys

P = c.c_void_p
N = c.c_long
CF = c.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
SEC = c.CDLL('/System/Library/Frameworks/Security.framework/Security')


def bind(lib, name, result, *args):
    fn = getattr(lib, name)
    fn.argtypes = list(args)
    fn.restype = result
    return fn


def symbol(lib, name):
    return P.in_dll(lib, name).value


def sec(name):
    return symbol(SEC, 'kSec' + name)


def data(b):
    return bind(CF, 'CFDataCreate', P, P, c.c_char_p, N)(None, b, len(b))


def string(value):
    return bind(CF, 'CFStringCreateWithCString', P, P, c.c_char_p, c.c_uint32)(None, value, 0x08000100)


def mapping(items):
    array = P * len(items)
    return bind(CF, 'CFDictionaryCreate', P, P, P, P, N, P, P)(
        None, array(*(sec(k) for k in items)), array(*items.values()), len(items), None, None)


def encode(value):
    if not value:
        raise RuntimeError('Keychain operation failed')
    size = bind(CF, 'CFDataGetLength', N, P)(value)
    raw = bind(CF, 'CFDataGetBytePtr', P, P)(value)
    return base64.b64encode(c.string_at(raw, size)).decode('ascii')


def key(create):
    tag = data(b'ceo.richos.richmeet.host.v1')
    yes = symbol(CF, 'kCFBooleanTrue')
    no = symbol(CF, 'kCFBooleanFalse')
    query = mapping({'Class': sec('ClassKey'), 'AttrKeyClass': sec('AttrKeyClassPrivate'),
                     'AttrKeyType': sec('AttrKeyTypeECSECPrimeRandom'),
                     'AttrApplicationTag': tag, 'ReturnRef': yes})
    ref = P()
    status = bind(SEC, 'SecItemCopyMatching', c.c_int, P, P)(query, c.byref(ref))
    if status == 0:
        return ref
    if status != -25300 or not create:
        raise RuntimeError('Keychain unavailable')
    options = mapping({'AttrApplicationTag': tag, 'AttrLabel': string(b'RichMeet host'),
                       'AttrIsPermanent': yes, 'AttrIsExtractable': no,
                       'AttrAccessible': sec('AttrAccessibleWhenUnlockedThisDeviceOnly'),
                       'AttrSynchronizable': no})
    bits = c.c_int(256)
    count = bind(CF, 'CFNumberCreate', P, P, N, P)(None, 3, c.byref(bits))
    attrs = mapping({'AttrKeyType': sec('AttrKeyTypeECSECPrimeRandom'),
                     'AttrKeySizeInBits': count, 'PrivateKeyAttrs': options})
    result = bind(SEC, 'SecKeyCreateRandomKey', P, P, P)(attrs, None)
    if not result:
        raise RuntimeError('Keychain creation failed')
    return result


def main(action):
    if action in ('init', 'public'):
        public = bind(SEC, 'SecKeyCopyPublicKey', P, P)(key(action == 'init'))
        if not public:
            raise RuntimeError('Public key unavailable')
        print(encode(bind(SEC, 'SecKeyCopyExternalRepresentation', P, P, P)(public, None)))
        return
    body = sys.stdin.buffer.read(1024)
    if action == 'sign' and re.fullmatch(
            rb'RICHMEET-HOST-V2\nhttps://meet\.richos\.ceo\n[0-9]{1,16}\n[\w-]{32}\nPOST\n/api/(claim|recover|create|publish|move|upload|ticket)\n[a-f0-9]{64}', body):
        sign = bind(SEC, 'SecKeyCreateSignature', P, P, P, P, P)
        print(encode(sign(key(False), sec('KeyAlgorithmECDSASignatureMessageX962SHA256'), data(body), None)))
        return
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

