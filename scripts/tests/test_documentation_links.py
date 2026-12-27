from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]


class DocumentationLinkTests(unittest.TestCase):
    def test_links_between_documents_lead_to_existing_files_and_headings(self):
        names = subprocess.check_output(['git', 'ls-files', '--cached', '--others', '--exclude-standard', '*.md'],
                                        cwd=ROOT, text=True).splitlines()
        for name in names:
            path = ROOT / name
            if name.startswith('.agents/') or not path.exists():
                continue
            for link in re.findall(r'\]\(([^)\s]+)\)', path.read_text()):
                if re.match(r'[a-z]+:', link):
                    continue
                with self.subTest(document=name, link=link):
                    file, _, heading = link.partition('#')
                    target = (path.parent / file).resolve() if file else path
                    self.assertTrue(target.exists())
                    if heading:
                        titles = re.findall(r'(?m)^#+ (.+)$', target.read_text())
                        anchors = [re.sub(r'[^\w\- ]', '', title.lower()).replace(' ', '-') for title in titles]
                        self.assertIn(heading, anchors)


if __name__ == '__main__':
    unittest.main()
