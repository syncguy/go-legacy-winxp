// Fixture for mkwinsyscall v0.45.0's explicit fail-condition syntax.
package windows

//sys FixtureBoolean(buf []byte) (err error) [failretval&0xff==0] = advapi32.SystemFunction036
//sys FixtureDefault(buf []byte) (err error) = bcryptprimitives.ProcessPrng
