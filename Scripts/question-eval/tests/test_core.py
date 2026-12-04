import json, pathlib, sys, unittest
HERE = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import core, systems

CASES = [{'name': 'm', 'utterances': [
    {'speaker': 'Sam', 'text': 'The job failed.'},
    {'speaker': 'You', 'text': 'How many runs failed?', 'label': 'ask'},
    {'speaker': 'Sam', 'text': 'How was your weekend?', 'label': 'question'},
    {'speaker': 'You', 'text': 'What I want is a fix.'},
]}]

def results(item_list, up):
    """A system that is up on the items whose id `up` accepts."""
    return {it['id']: {'id': it['id'], 'show': up(it), 'ms': 1.0} for it in item_list}

class Check(unittest.TestCase):
    def test_shipped_cases_are_valid(self):
        self.assertEqual(core.check(json.loads((HERE / 'cases.json').read_text())), [])

    def test_problems(self):
        bad = [{'name': 'a', 'utterances': [{'speaker': 'You', 'text': ' ', 'label': 'maybe'}]}, {'name': 'a', 'utterances': []}]
        problems = core.check(bad)
        self.assertIn('a#0: no text', problems)
        self.assertTrue(any('maybe' in p for p in problems))
        self.assertIn('a: name used twice', problems)
        self.assertIn('a: no utterances', problems)

class Items(unittest.TestCase):
    def test_whole_utterances(self):
        its = core.items(CASES)
        self.assertEqual([it['id'] for it in its], ['m#0@3', 'm#1@4', 'm#2@4', 'm#3@6'])
        self.assertEqual(its[1]['track'], 'mic')
        self.assertEqual(its[0]['track'], 'others')
        self.assertEqual(its[2]['context'], ['Sam: The job failed.', 'You: How many runs failed?'])

    def test_prefixes_cut_after_each_word(self):
        its = [it for it in core.items(CASES, prefixes=True) if it['index'] == 1]
        self.assertEqual([it['text'] for it in its], ['How', 'How many', 'How many runs', 'How many runs failed?'])

    def test_context_is_capped(self):
        many = [{'name': 'c', 'utterances': [{'speaker': 'Sam', 'text': f'line {i}'} for i in range(10)]}]
        self.assertEqual(len(core.items(many, context=3)[-1]['context']), 3)

    def test_bare(self):
        self.assertEqual(core.bare("Priya, what's the rate - today?"), "priya what's the rate today")
        its = core.items(CASES, bare_text=True)
        self.assertEqual(its[1]['text'], 'how many runs failed')
        self.assertEqual(its[2]['context'][0], 'Sam: the job failed')

class Score(unittest.TestCase):
    def test_perfect(self):
        its = core.items(CASES)
        s = core.score(CASES, its, results(its, lambda it: it['index'] == 1))
        self.assertEqual((s['tp'], s['fp'], s['fn']), (1, 0, 0))
        self.assertEqual((s['precision'], s['recall']), (1.0, 1.0))

    def test_question_target_counts_both_labels(self):
        its = core.items(CASES)
        s = core.score(CASES, its, results(its, lambda it: it['text'].endswith('?')), target='question')
        self.assertEqual((s['tp'], s['fp'], s['fn']), (2, 0, 0))
        s = core.score(CASES, its, results(its, lambda it: it['text'].endswith('?')), target='ask')
        self.assertEqual((s['tp'], s['fp']), (1, 1))

    def test_early_pill(self):
        its = core.items(CASES, prefixes=True)
        s = core.score(CASES, its, results(its, lambda it: it['index'] == 1 and it['k'] >= 2))
        self.assertEqual(s['before_end'], 1)
        self.assertEqual(s['median_words_early'], 2)

    def test_a_pill_that_comes_and_goes_is_a_false_pill(self):
        its = core.items(CASES, prefixes=True)
        s = core.score(CASES, its, results(its, lambda it: it['index'] == 3 and it['k'] == 1))
        self.assertEqual(s['fp'], 1)
        self.assertEqual(s['dropped'], 1)
        self.assertEqual(s['false_pills'][0]['shown_at'], 1)

    def test_missing_results_are_counted_not_shown(self):
        its = core.items(CASES)
        s = core.score(CASES, its, {})
        self.assertEqual((s['missing'], s['fn'], s['precision']), (4, 1, None))

    def test_threshold_uses_scores(self):
        its = core.items(CASES)
        res = {it['id']: {'id': it['id'], 'score': 0.9 if it['index'] == 1 else 0.4} for it in its}
        self.assertEqual(core.score(CASES, its, res, threshold=0.5)['precision'], 1.0)
        self.assertEqual(core.score(CASES, its, res, threshold=0.3)['fp'], 3)
        self.assertEqual(core.thresholds(res), [0.4, 0.9])

class Baselines(unittest.TestCase):
    def test_mark_waits_for_the_question_mark(self):
        self.assertFalse(systems.mark({'text': 'How many runs'})['show'])
        self.assertTrue(systems.mark({'text': 'How many runs failed?'})['show'])

    def test_opener_fires_on_the_first_word(self):
        self.assertTrue(systems.opener({'text': 'How'})['show'])
        self.assertTrue(systems.opener({'text': "What's"})['show'])
        self.assertFalse(systems.opener({'text': 'The job'})['show'])

class Helpers(unittest.TestCase):
    def test_percentile(self):
        self.assertEqual(core.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 95), 10)
        self.assertEqual(core.percentile([5], 50), 5)
        self.assertIsNone(core.percentile([], 95))

    def test_counted(self):
        self.assertEqual(core.counted(1, 'case'), '1 case')
        self.assertEqual(core.counted(2, 'case'), '2 cases')

if __name__ == '__main__':
    unittest.main()
