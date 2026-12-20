import json, os, subprocess, pathlib, unittest
class OwnerSummary(unittest.TestCase):
    def test_local(self):
        path=pathlib.Path(__file__).resolve().parents[1]/'Resources/owner.py'
        self.assertTrue(path.is_file(), 'owner summary not implemented')
        out=subprocess.check_output(['/usr/bin/python3',str(path),'agy-cli'],timeout=20)
        self.assertNotIn(b'@',out)
        data=json.loads(out)
        self.assertEqual(list(data), ['agy-cli'])
        for key, fields in data['agy-cli'].items():
            self.assertRegex(key,r'^[a-f0-9]{64}$')
            self.assertFalse(set(fields)-{'enabled','all','windows','amounts','rate_limit_tier','remark'})
if __name__=='__main__':unittest.main()
