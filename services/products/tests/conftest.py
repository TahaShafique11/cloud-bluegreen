import os

# Fake settings, set before the app is imported, so a test can never reach a real AWS account.
os.environ.pop("AWS_PROFILE", None)
os.environ.update(
    AWS_ACCESS_KEY_ID="test",
    AWS_SECRET_ACCESS_KEY="test",
    AWS_DEFAULT_REGION="us-east-1",
    SESSION_SECRET="only-for-tests-only-for-tests-only-for-tests",
)
