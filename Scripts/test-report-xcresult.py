#!/usr/bin/env python3
"""Unit tests for Scripts/report-xcresult.py."""

import importlib.util
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().with_name("report-xcresult.py")
SPEC = importlib.util.spec_from_file_location("report_xcresult", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class ReportXCResultTests(unittest.TestCase):
    def test_format_report_includes_failures_and_slowest_tests(self):
        summary = {
            "result": "Failed",
            "totalTestCount": 3,
            "passedTests": 2,
            "failedTests": 1,
            "skippedTests": 0,
            "startTime": 100.0,
            "finishTime": 112.5,
            "testFailures": [
                {
                    "targetName": "KeyboardUITests",
                    "testName": "testSwipeAlternativesAndDelete()",
                    "testIdentifierString": "KeyboardUITests/testSwipeAlternativesAndDelete()",
                    "failureText": "XCTAssertEqual failed: (\"To\") is not equal to (\"Too\")",
                }
            ],
        }
        tests_payload = {
            "testNodes": [
                {
                    "nodeType": "UI test bundle",
                    "name": "KeyboardUITests",
                    "children": [
                        {
                            "nodeType": "Test Suite",
                            "name": "KeyboardUITests",
                            "children": [
                                {
                                    "nodeType": "Test Case",
                                    "name": "testFast()",
                                    "nodeIdentifier": "KeyboardUITests/testFast()",
                                    "result": "Passed",
                                    "durationInSeconds": 0.4,
                                },
                                {
                                    "nodeType": "Test Case",
                                    "name": "testSlow()",
                                    "nodeIdentifier": "KeyboardUITests/testSlow()",
                                    "result": "Passed",
                                    "durationInSeconds": 9.25,
                                },
                                {
                                    "nodeType": "Test Case",
                                    "name": "testSwipeAlternativesAndDelete()",
                                    "nodeIdentifier": "KeyboardUITests/testSwipeAlternativesAndDelete()",
                                    "result": "Failed",
                                    "durationInSeconds": 3.1,
                                },
                            ],
                        }
                    ],
                }
            ]
        }

        console, markdown = MODULE.format_report(summary, tests_payload, label="UI Tests", top_n=2)
        self.assertIn("UI Tests: Failed (2/3 passed, 1 failed, 0 skipped in 12.5s)", console)
        self.assertIn("XCTAssertEqual failed", console)
        self.assertIn("9.25s [Passed] KeyboardUITests/testSlow()", console)
        self.assertIn("3.10s [Failed] KeyboardUITests/testSwipeAlternativesAndDelete()", console)
        self.assertNotIn("testFast()", console)
        self.assertIn("### UI Tests: Failed", markdown)
        self.assertIn("`KeyboardUITests/testSwipeAlternativesAndDelete()`", markdown)


if __name__ == "__main__":
    unittest.main()
